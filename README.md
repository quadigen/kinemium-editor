# kinemium-editor

The official editor interface for Kinemium, written entirely in Luau.

This repository contains the UI, tools, panels, and other editor-side functionality that make up the Kinemium Editor. Rather than being compiled directly into the engine, the editor is maintained separately and loaded dynamically at runtime.

When Kinemium starts in editor mode, the engine automatically fetches and caches the appropriate version of this repository, then executes the editor through Kinemium's Luau runtime.

Keeping the editor separate from the engine allows the UI and editor tooling to be updated independently without requiring the entire engine to be rebuilt.

## 2D viewport

When the workspace is 2D, click a Part2D, Sprite2D or other 2D object in the
viewport to select it. Drag to move it, use the handles to resize it, and use
the Rotate tool to turn it, the same as GUI objects. Snapping, guides, undo,
nudging with the arrow keys, copy and paste all work. Grouping 2D objects puts
them in a Model2D. Screen GUI is drawn over the world, so it is picked first.

Pan with the middle mouse button or Space + left drag, and scroll to zoom
around the pointer.

## Material Maker

Open **Material Editor** from the Home toolbar and select **Graph**. Use **Add
node** to search for sources, color operations, number operations, or Switch
Texture. Click a Color node's swatch to open the color picker. Click the image
row of a Texture node to open the native file picker. Its inspector also
accepts a path or content URI.

Drag a wire between matching port icons, or click the output and input in
order. Right-click an input to disconnect it. Drag a node header to move it.
Drag the grid to pan, hold Space or the middle mouse button to drag over
nodes, or toggle **Pan** in the toolbar. Scroll to zoom and use **Frame all**
to recenter the graph.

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
