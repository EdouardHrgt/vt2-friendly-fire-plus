return {
	run = function()
		fassert(rawget(_G, "new_mod"), "`Friendly Fire+` mod must be lower than Vermintide Mod Framework in your launcher's load order.")

		new_mod("friendlyFireRework", {
			mod_script       = "scripts/mods/friendlyFireRework/friendlyFireRework",
			mod_data         = "scripts/mods/friendlyFireRework/friendlyFireRework_data",
			mod_localization = "scripts/mods/friendlyFireRework/friendlyFireRework_localization",
		})
	end,
	packages = {
		"resource_packages/friendlyFireRework/friendlyFireRework",
	},
}
