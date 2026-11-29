# kinemium-editor

The official editor interface for Kinemium, written entirely in Luau.

This repository contains the UI, tools, panels, and other editor-side functionality that make up the Kinemium Editor. Rather than being compiled directly into the engine, the editor is maintained separately and loaded dynamically at runtime.

When Kinemium starts in editor mode, the engine automatically fetches and caches the appropriate version of this repository, then executes the editor through Kinemium's Luau runtime.

Keeping the editor separate from the engine allows the UI and editor tooling to be updated independently without requiring the entire engine to be rebuilt.

## Material Maker

Open **Material Maker** from the Home toolbar. In the **Graph** tab, add a
Texture, Color, Number, Mix Colors, or Multiply Numbers node. Drag a wire from
an output socket to a matching input, or click the two sockets in order.
Right-click an input socket to disconnect it. Drag a node header to move the
node, drag with the middle mouse button to pan, and use the wheel to zoom.

The sphere updates as the graph changes. Unlinked material inputs use the
Surface and Textures settings. **Save Variant** stores the graph and its
resolved properties together. Existing variants open with starter nodes that
follow their current properties.

### Path2D

`@internal/path2d` exposes Roblox-style control points and cubic Bézier
sampling. Tangents are relative to each point. The module uses Roblox's
native instance where available and renders a Luau spline in Kinemium.

```luau
local Path2D = require("@internal/path2d")
local point = Path2D.ControlPoint.new
local offset = UDim2.fromOffset

local path = Path2D.new(guiParent)
path.Thickness = 2
path:SetControlPoints({
    point(offset(20, 40), offset(0, 0), offset(60, 0)),
    point(offset(200, 140), offset(-60, 0), offset(0, 0)),
})

local halfwayByDistance = path:GetPositionOnCurveArcLength(0.5)
```
