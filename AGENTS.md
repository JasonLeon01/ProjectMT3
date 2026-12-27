# ProjectMT3

This project recreates the game in the sibling Mota directory using Ludork. Mota provides the reference mechanics and original assets; runtime behavior, UI, input, and data generation follow Ludork conventions.

## Engine and project ownership

- Do not run `git add`, `git commit`, or `git rebase` on your own initiative. Preserve existing working tree changes.
- Limit changes to the request and leave unrelated content untouched. Reuse existing logic where possible, and remove temporary test code when finished.
- For engine updates, compare the revisions in `.github/ludork-sync.json` with the local Ludork commit. Follow `.github/scripts/sync-ludork.cjs` for shared paths and exclusions. Compose `Game/` with the `GameTemplates/MOTA/` overlay. Merge changes into project-owned scripts and data selectively. Preserve ProjectMT3's entry name, server Lua, custom enums, Controllers and game rules. Record the verified upstream SHA for each synchronized target.
- Follow Ludork's HarmonyOS API 22 restrictions in all first-party C++ code, including PreviewHost, even in C++20 mode.
  - Use `<algorithm>` with iterator pairs and explicit predicates or comparators instead of `std::ranges` algorithms and member projections.
  - Never capture structured binding names directly in lambdas, explicitly or implicitly. For `const auto& [name, value]`, use `[&fieldName = name]` for a synchronous lookup or `[fieldName = name]` for an owned copy.
- Do not reimplement native features in Lua. Before using or adding a standard math function, inspect the current engine API, stubs, and native implementation to confirm its parameters, return types, and boundary semantics, then reuse it directly.
- Keep public Lua declarations in matching `Scripts/stub/**/*.d.lua` files and handwritten editor metadata in sibling `*_meta.lua` files. Pure enum modules keep their annotations inline. Defer every `require` in `Scripts/GlobalFunctions/` until a function needs it.
- Follow the project’s `.clang-format` for first-party C++ and `.luafmt.toml` for authored Lua. Run EmmyLua diagnostics for the full client workspace after refreshing the stubs. Server Lua uses its own workspace.
- Build the native project to regenerate bindings, native stubs and metadata before running Ludork Export. Export owns generated UI code, data enums, embedded programs and `Data/DefaultMaterial.json`. Keep generated programs with their source data. Leave the local Blueprint debug cache in `EditorCache/`. Never hand-edit generated output.
- Desktop Live Debug loads `LudorkLiveDebug` through the application host. Keep map scenes derived from `Source.Scenes.MapSceneBase`. The Lua `DEBUG` flag describes the client build configuration independently of the debugger.

## Data and Actor components

- Keep editable Blueprint graphs, `attrs`, `attrDefs` and Script Mixin references intact. Export writes `compiledContent` at the root of Blueprints and Common Functions and under `members[ID]._graph` for General Data events. Its `lua` and `meta` fields are arrays of source lines in development. Only package staging may convert both to bytecode. Keep material graphs and their exported GLSL, uniforms, frame usage and analysis together.
- Declare local Actor components in the ordered Blueprint `components` array. Each entry has a unique case-sensitive `name`, a fully qualified `type` and an `attrs` object. Lua classes declare inherited components in class-level `Meta.Components`. Look up a named component with `actor:findComponentByName(name)` and check its type before use. The component list is fixed at runtime.
- Override only changed inherited members in `componentOverrides[name]` on the child Blueprint or `BPClassVarChanged[tag].componentOverrides[name]` on a map. Preserve other overrides and distinguish an omitted list from an explicit empty list. When renaming a component, check descendant Blueprints, maps, Lua references and saved child paths.
- Each Actor can have at most one Light, one Billboard and one Instanced Sprite component. Emitters and Child Actor components may repeat under distinct names. Store sprite frames as `[[x, y, width, height]]` and keep instance IDs local to their live component. Use `Global.GameMap.InstanceContacts` for collision and overlap events.
- Use `ChildActorComponent.ChildTag` for map children and previews. Persist only roots as added or region-moved Actors. Store player child offsets or destruction in the optional `players[ID].childActors` field of version 1 saves. Preserve per-player maps, telepoints, shops and project variables.
- Use the map layer visibility API for temporary layer changes. Hidden layers pause their Actors and exclude them from rendering and spatial interaction. Keep the controlling event on a visible layer. Map scenes show the virtual joystick on entry and hide it on exit when available.

## ProjectMT3 gameplay and assets

- Use existing window backgrounds and borders, declarative UI assets, and handwritten Controllers. Preserve the original dimensions and positions of icons and breath assets.
- Follow the existing asset layout: animation images in `Assets/Animations`, item/equipment icons in `Assets/Icons`, static system UI images (including HUD utility icons) in `Assets/System`, and animation definitions in `Data/Animations`. Declarative assets and Controllers must share the same image path instead of duplicating a system UI image under `Assets/Icons`.
- Keep battle logic in the window Controller and split it into actions. Handle keys in `onKeyDown`, advance timing with `Timer`, and react to state changes with `watch`.
- Battles use temporary HP and breath values. Write them back on victory, discard them on retreat, and enter Game Over on death.
- `crit` is the damage callback in Lua Config. General Data's `CritAnimationKey` selects the critical-hit animation. A successful critical hit adds 5 fatigue, taking effect on the next attack.
- Battle specials include `DeathCurse`, `Frost`, `Ambush`, `Burn`, `ArmorBreak`, `Thunder`, and `AuraField`. Post-battle specials include `Reborn`, `Ember`, `Glacial`, `BurstFlame`, and `Snowland`. Ambush doubles melee attack only in the opening battle panel and damage estimates; the handbook and encyclopedia show the original attack. Preserve map specials and existing damage estimates.
- Poison and weakness gain stacks after a valid attack resolves. Keep them on victory and discard them on retreat. Each poison stack deals 1 additional HP damage with separate floating text. Life steal uses only the HP actually removed by the attack itself, excludes poison damage, and cannot heal above `MAXHP`.
