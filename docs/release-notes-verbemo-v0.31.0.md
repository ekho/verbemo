## [0.31.0](https://github.com/ekho/verbemo/compare/verbemo-v0.30.0...verbemo-v0.31.0) (2026-12-11)

### Features

* **actions:** bound parallel scripts by one configurable deadline ([2de8eb1](https://github.com/ekho/verbemo/commit/2de8eb177cc13c74b02f8508b438fe13a4a60ba4)), closes [#151](https://github.com/ekho/verbemo/issues/151)
* **library:** notify actions when meetings are created and edited ([4b5febb](https://github.com/ekho/verbemo/commit/4b5febb36521ab161bf048526cabe8d5e833720a)), closes [#153](https://github.com/ekho/verbemo/issues/153)
* **library:** wait for actions before recycling a meeting ([d6b5a47](https://github.com/ekho/verbemo/commit/d6b5a47662e1f74a0417e2fc789aab0ce4672faf)), closes [#152](https://github.com/ekho/verbemo/issues/152)
* **macos:** run configured actions after saving a summary ([fbf02d3](https://github.com/ekho/verbemo/commit/fbf02d3da837a452e997154aaf1b8d980da9f85e)), closes [#148](https://github.com/ekho/verbemo/issues/148)
* **processing:** announce saved audio, transcripts and speaker labels ([08befc9](https://github.com/ekho/verbemo/commit/08befc92a737858a704c6c123c20ca26427a1bc5)), closes [#154](https://github.com/ekho/verbemo/issues/154)
* **processing:** dispatch actions after failed meeting attempts ([1f83ee9](https://github.com/ekho/verbemo/commit/1f83ee945ce713865e3d637fcf84be7cfadf2d2e)), closes [#155](https://github.com/ekho/verbemo/issues/155)
* **settings:** manage independent meeting event actions ([e741736](https://github.com/ekho/verbemo/commit/e7417364f86d2c92b1c645f7d29b158dbdba5bb5)), closes [#150](https://github.com/ekho/verbemo/issues/150)
* **windows:** dispatch saved summary actions in the background ([5301993](https://github.com/ekho/verbemo/commit/5301993114cfc5a9c0fd26728b0edae71e30afb7)), closes [#149](https://github.com/ekho/verbemo/issues/149)
* действия по событиям встреч на macOS и Windows ([#156](https://github.com/ekho/verbemo/issues/156)) ([0c6b7b7](https://github.com/ekho/verbemo/commit/0c6b7b7ecfd87546d0c5c7ccb08325e48db26936)), closes [#147](https://github.com/ekho/verbemo/issues/147) [#148](https://github.com/ekho/verbemo/issues/148) [#149](https://github.com/ekho/verbemo/issues/149) [#150](https://github.com/ekho/verbemo/issues/150) [#151](https://github.com/ekho/verbemo/issues/151) [#152](https://github.com/ekho/verbemo/issues/152) [#153](https://github.com/ekho/verbemo/issues/153) [#154](https://github.com/ekho/verbemo/issues/154) [#155](https://github.com/ekho/verbemo/issues/155)

### Bug Fixes

* **actions:** honor current settings and the deadline at dispatch ([9b9c6af](https://github.com/ekho/verbemo/commit/9b9c6af55586230c836040856c84911c2c25614f)), closes [#150](https://github.com/ekho/verbemo/issues/150) [#151](https://github.com/ekho/verbemo/issues/151) [#153](https://github.com/ekho/verbemo/issues/153) [#154](https://github.com/ekho/verbemo/issues/154) [#155](https://github.com/ekho/verbemo/issues/155)
* **windows:** keep background actions from locking meeting folders ([963bcfe](https://github.com/ekho/verbemo/commit/963bcfe83c79527a9bb31897cf973edfb0efd296)), closes [#151](https://github.com/ekho/verbemo/issues/151) [#152](https://github.com/ekho/verbemo/issues/152) [#154](https://github.com/ekho/verbemo/issues/154) [#155](https://github.com/ekho/verbemo/issues/155)
