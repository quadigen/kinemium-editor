if (IsServer or IsClient) or IsPlaytest then
	return nil
end

local exporter = require("@internal/exporter")

return {
	name = "Projects",
	buttons = {
		{
			name = "Export",
			icon = "MeshPart.svg",
			callback = function()
				exporter.Toggle()
			end,
		},
	},
}
