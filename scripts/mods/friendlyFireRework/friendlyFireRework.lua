-- Friendly Fire+
-- Quand un allié te touche :
--   * plus de flèche de direction (indicateur de dégâts) ni de secousse de caméra ;
--   * à la place, ta barre de vie passe au rouge puis revient à la normale,
--     et le portrait de l'allié qui t'a touché clignote en rouge.
--
-- L'animation modifie seulement les COULEURS des éléments existants du HUD
-- (barre de vie, portrait). Elle ne dessine rien à une position fixe : elle
-- suit donc la barre et les portraits où qu'ils soient et quelle que soit leur
-- taille (HUD déplacé, redimensionné, manette, mods d'interface...).
--
-- Le marqueur de viseur quand c'est TOI qui touches un allié n'est pas modifié.
local mod = get_mod("friendlyFireRework")

-- TEST : commande /ffr_test et lignes [FFR] dans le journal du jeu.
-- À mettre à false avant la publication.
local DEBUG_COMMANDS = false

local function debug_log(text, ...)
	if DEBUG_COMMANDS then
		print("[FFR] " .. string.format(text, ...))
	end
end

-- Durées de l'animation (secondes).
local BAR_HOLD = 0.45 -- barre entièrement rouge
local BAR_FADE = 0.75 -- retour progressif à la couleur normale
local PORTRAIT_BLINK = 0.3 -- durée d'un clignotement du portrait
local PORTRAIT_BLINKS = 3 -- nombre de clignotements

-- =====================================================================
-- Hooks posés dès que la classe du jeu existe (certaines ne sont chargées
-- qu'en entrant en mission).
-- =====================================================================
local pending_hooks = {}

local function resolve(path)
	local object = _G

	for part in path:gmatch("[^%.]+") do
		if type(object) ~= "table" then
			return nil
		end

		object = rawget(object, part)
	end

	return object
end

local function apply_pending_hooks()
	for i = #pending_hooks, 1, -1 do
		local entry = pending_hooks[i]
		local object = resolve(entry.path)

		if type(object) == "table" and type(object[entry.method]) == "function" then
			mod[entry.kind](mod, object, entry.method, entry.callback)
			table.remove(pending_hooks, i)
		end
	end
end

local function hook_when_ready(kind, path, method, callback)
	pending_hooks[#pending_hooks + 1] = { kind = kind, path = path, method = method, callback = callback }
	apply_pending_hooks()
end

-- =====================================================================
-- Outils
-- =====================================================================
local function local_player_unit()
	local player = Managers.player and Managers.player:local_player()

	return player and player.player_unit
end

-- Vrai si `attacker` est un joueur (ou bot) du même camp que `victim`, autre que lui.
local function is_friendly_fire(attacker, victim)
	if not attacker or attacker == victim then
		return false
	end

	local side_manager = Managers.state and Managers.state.side

	return side_manager ~= nil and side_manager:is_player_friendly_fire(attacker, victim)
end

-- =====================================================================
-- Animation
-- =====================================================================
-- Cadres du HUD en cours d'animation : [UnitFrameUI] = temps écoulé.
-- Tables "faibles" : un cadre détruit par le jeu disparaît tout seul.
local bar_anims = setmetatable({}, { __mode = "k" })
local portrait_anims = setmetatable({}, { __mode = "k" })
local unit_frames_handler = nil

local function health_widget(frame)
	local ok, widget = pcall(frame._widget_by_feature, frame, "health", "dynamic")

	return ok and widget or nil
end

local function portrait_widget(frame)
	local ok, widget = pcall(frame._widget_by_feature, frame, "default", "static")

	return ok and widget or nil
end

-- Le HUD ne redessine un élément que s'il est marqué « modifié » : sans ça,
-- un changement de couleur n'apparaît pas (ou reste figé à l'écran).
local function redraw(frame, widget)
	if widget and widget.element then
		widget.element.dirty = true
	end

	pcall(frame.set_dirty, frame)
end

-- Barre de vie : la partie colorée (hp_bar) disparaît et laisse voir la barre
-- du dessous teintée en rouge (comme quand on est à terre), puis réapparaît en fondu.
local function update_bar(frame, elapsed)
	local widget = health_widget(frame)

	if not widget then
		return true
	end

	local style = widget.style
	local hp_color = style.hp_bar and style.hp_bar.color
	local total_color = style.total_health_bar and style.total_health_bar.color
	local knocked_down = widget.content.total_health_bar and widget.content.total_health_bar.is_knocked_down
	local finished = elapsed >= BAR_HOLD + BAR_FADE

	if not hp_color or not total_color then
		return true
	end

	if finished or knocked_down then
		-- Fin (ou joueur à terre : le jeu gère alors lui-même sa barre rouge).
		hp_color[1] = 255

		if not knocked_down then
			total_color[2], total_color[3], total_color[4] = 255, 255, 255
		end

		return true
	end

	total_color[2], total_color[3], total_color[4] = 255, 0, 0

	if elapsed < BAR_HOLD then
		hp_color[1] = 0
	else
		hp_color[1] = math.floor(255 * (elapsed - BAR_HOLD) / BAR_FADE)
	end

	return false
end

-- Portrait : teinte rouge qui pulse PORTRAIT_BLINKS fois.
-- Seul le rouge/vert/bleu est touché : la transparence reste gérée par le jeu
-- (portrait qui pulse quand l'allié est à terre, caché quand il est mort...).
local function update_portrait(frame, elapsed)
	local widget = portrait_widget(frame)
	local color = widget and widget.style.character_portrait and widget.style.character_portrait.color

	if not color then
		return true
	end

	if elapsed >= PORTRAIT_BLINK * PORTRAIT_BLINKS then
		color[2], color[3], color[4] = 255, 255, 255

		return true
	end

	local k = 0.5 - 0.5 * math.cos(2 * math.pi * elapsed / PORTRAIT_BLINK)
	local other = math.floor(255 * (1 - 0.8 * k))

	color[2], color[3], color[4] = 255, other, other

	return false
end

local function start_animation(attacker_unit)
	local handler = unit_frames_handler

	if not handler then
		debug_log("animation : pas de gestionnaire de cadres (HUD caché ou remplacé ?)")
		return
	end

	local own = handler._unit_frames and handler._unit_frames[1]

	if own and own.widget then
		bar_anims[own.widget] = 0
	end

	local attacker_player = Managers.player:owner(attacker_unit)
	local ally = attacker_player and handler.unit_frame_by_player and handler.unit_frame_by_player[attacker_player]

	if ally and ally.widget then
		portrait_anims[ally.widget] = 0
	end

	if DEBUG_COMMANDS then
		local frames = {}

		for i, frame in ipairs(handler._unit_frames or {}) do
			local player = frame.player_data and frame.player_data.player
			frames[#frames + 1] = string.format("%d=%s%s", i, player and tostring(player:name()) or "vide", frame == ally and "(attaquant)" or "")
		end

		debug_log("animation : ma barre=%s, attaquant=%s, portrait allié=%s, cadres : %s",
			tostring(own and own.widget ~= nil), attacker_player and tostring(attacker_player:name()) or "inconnu",
			tostring(ally ~= nil), table.concat(frames, " "))
	end
end

local function stop_all_animations()
	for frame in pairs(bar_anims) do
		pcall(update_bar, frame, math.huge)
		redraw(frame, health_widget(frame))
	end

	for frame in pairs(portrait_anims) do
		pcall(update_portrait, frame, math.huge)
		redraw(frame, portrait_widget(frame))
	end

	bar_anims = setmetatable({}, { __mode = "k" })
	portrait_anims = setmetatable({}, { __mode = "k" })
end

-- =====================================================================
-- Hooks
-- =====================================================================
local hide_friendly_indicator = false
local swallow_camera_shake = false

-- 1) Flèche de direction : pendant la mise à jour de l'indicateur de dégâts,
--    le réglage « afficher le tir allié » est lu comme désactivé. Le jeu saute
--    alors lui-même les coups d'alliés (les coups d'ennemis restent affichés).
hook_when_ready("hook", "Application", "user_setting", function(func, setting, ...)
	if hide_friendly_indicator and setting == "friendly_fire_hit_marker" then
		return false
	end

	return func(setting, ...)
end)

hook_when_ready("hook", "DamageIndicatorGui", "update", function(func, self, ...)
	hide_friendly_indicator = true

	local ok, result = pcall(func, self, ...)

	hide_friendly_indicator = false

	if not ok then
		error(result, 0)
	end

	return result
end)

-- 2) Coup reçu : si c'est un allié qui a touché TON héros, pas de secousse de
--    caméra et on lance l'animation.
hook_when_ready("hook", "HitReactions.templates.player", "unit", function(func, unit, dt, context, t, hit, ...)
	local attacker = hit[DamageDataIndex.ATTACKER]
	local amount = hit[DamageDataIndex.DAMAGE_AMOUNT] or 0
	local damage_type = hit[DamageDataIndex.DAMAGE_TYPE]
	local friendly = amount > 0 and damage_type ~= "heal" and unit == local_player_unit() and is_friendly_fire(attacker, unit)

	if friendly then
		swallow_camera_shake = true
		start_animation(attacker)
	end

	local ok, result = pcall(func, unit, dt, context, t, hit, ...)

	swallow_camera_shake = false

	if not ok then
		error(result, 0)
	end

	return result
end)

hook_when_ready("hook", "PlayerUnitFirstPerson", "animation_event", function(func, self, event, ...)
	if swallow_camera_shake and event == "shake_get_hit" then
		return
	end

	return func(self, event, ...)
end)

-- 3) HUD : on retient le gestionnaire des cadres (pour retrouver la barre de
--    vie du joueur et le portrait de l'allié), et on anime les cadres concernés.
hook_when_ready("hook_safe", "UnitFramesHandler", "update", function(self)
	unit_frames_handler = self
end)

hook_when_ready("hook_safe", "UnitFrameUI", "update", function(self, dt)
	local elapsed = bar_anims[self]

	if elapsed then
		elapsed = elapsed + dt

		if update_bar(self, elapsed) then
			bar_anims[self] = nil

			if DEBUG_COMMANDS then
				local widget = health_widget(self)
				local style = widget and widget.style
				local tc = style and style.total_health_bar and style.total_health_bar.color
				local hc = style and style.hp_bar and style.hp_bar.color
				debug_log("barre : fin après %.2f s, total=%s, hp=%s, à terre=%s", elapsed,
					tc and table.concat(tc, ",") or "?", hc and table.concat(hc, ",") or "?",
					tostring(widget and widget.content.total_health_bar and widget.content.total_health_bar.is_knocked_down))
			end
		else
			bar_anims[self] = elapsed
		end

		redraw(self, health_widget(self))
	end

	elapsed = portrait_anims[self]

	if elapsed then
		elapsed = elapsed + dt

		if update_portrait(self, elapsed) then
			portrait_anims[self] = nil
			debug_log("portrait : fin après %.2f s", elapsed)
		else
			portrait_anims[self] = elapsed
		end

		redraw(self, portrait_widget(self))
	end
end)

-- =====================================================================
-- TEST : /ffr_test [dégâts] simule un coup d'un allié (bot ou joueur).
-- =====================================================================
if DEBUG_COMMANDS then
	mod:command("ffr_test", mod:localize("ffr_test_description"), function(amount)
		local me = local_player_unit()

		if not me or not Unit.alive(me) then
			mod:echo("[FFR] Lance une mission d'abord.")
			return
		end

		-- Premier allié vivant (bot ou joueur).
		local ally_unit

		for _, player in pairs(Managers.player:players()) do
			local unit = player.player_unit

			if unit and unit ~= me and Unit.alive(unit) then
				ally_unit = unit
				break
			end
		end

		if not ally_unit then
			mod:echo("[FFR] Aucun allié en vie (active les bots).")
			return
		end

		if Managers.player.is_server then
			-- Vrai coup, qui passe par tout le jeu : barre de vie, flèche, secousse...
			local direction = Vector3.normalize(Unit.local_position(me, 0) - Unit.local_position(ally_unit, 0))

			DamageUtils.add_damage_network(me, ally_unit, tonumber(amount) or 5, "torso", "slashing", nil, direction, "debug")
			mod:echo("[FFR] Coup d'allié simulé (%s dégâts).", tostring(tonumber(amount) or 5))
		else
			-- Hors hôte, le jeu refuse de créer des dégâts : animation seule.
			start_animation(ally_unit)
			mod:echo("[FFR] Pas hôte : animation seule (sans vrais dégâts).")
		end
	end)
end

-- =====================================================================
-- Événements VMF
-- =====================================================================
local retry_timer = 0

mod.update = function(dt)
	if #pending_hooks > 0 then
		retry_timer = retry_timer + dt

		if retry_timer >= 1 then
			retry_timer = 0
			apply_pending_hooks()
		end
	end
end

mod.on_game_state_changed = function(status, state_name)
	apply_pending_hooks()

	if state_name == "StateIngame" then
		stop_all_animations()
		unit_frames_handler = nil
	end
end

mod.on_disabled = function()
	stop_all_animations()
	hide_friendly_indicator = false
	swallow_camera_shake = false
end
