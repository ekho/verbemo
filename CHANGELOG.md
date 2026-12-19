## [0.37.0](https://github.com/ekho/verbemo/compare/verbemo-v0.36.0...verbemo-v0.37.0) (2026-12-19)

### Features

* **mcp:** extend desktop controls, batch deletion and persistent operation history ([#169](https://github.com/ekho/verbemo/issues/169)) ([1a159a4](https://github.com/ekho/verbemo/commit/1a159a45bccb4f70f0d14be45ee8feb4a3b3579c))

## [0.36.0](https://github.com/ekho/verbemo/compare/verbemo-v0.35.0...verbemo-v0.36.0) (2026-12-19)

### Features

* **mcp:** управление встречами, записью, обработкой и настройками на macOS и Windows ([#168](https://github.com/ekho/verbemo/issues/168)) ([06798c5](https://github.com/ekho/verbemo/commit/06798c5a5bd1c5ffe9b5e6e51626cccd91255081))

## [0.35.0](https://github.com/ekho/verbemo/compare/verbemo-v0.34.0...verbemo-v0.35.0) (2026-12-19)

### Features

* **mcp:** управление скриптами, вебхуками и отправкой архива с подтверждением ([#166](https://github.com/ekho/verbemo/issues/166)) ([ed15362](https://github.com/ekho/verbemo/commit/ed15362f1e912d22c5b29b9b109d9483de78f95f))

## [0.34.0](https://github.com/ekho/verbemo/compare/verbemo-v0.33.0...verbemo-v0.34.0) (2026-12-18)

### Features

* **events:** добавить отправку записей за выбранный период и отключение обработчиков ([#164](https://github.com/ekho/verbemo/issues/164)) ([c8b6f59](https://github.com/ekho/verbemo/commit/c8b6f59053d354469009e0289bbce0fbfaa4a621))

## [0.33.0](https://github.com/ekho/verbemo/compare/verbemo-v0.32.2...verbemo-v0.33.0) (2026-12-18)

### Features

* **webhooks:** добавить версии расшифровок, календарь и участников встреч ([#163](https://github.com/ekho/verbemo/issues/163)) ([eaef1e8](https://github.com/ekho/verbemo/commit/eaef1e8c690c82088e7c004807545be74b912ff6))

## [0.32.2](https://github.com/ekho/verbemo/compare/verbemo-v0.32.1...verbemo-v0.32.2) (2026-12-17)

### Bug Fixes

* **macos:** устранить падение при переключении между скриптом и вебхуком ([#162](https://github.com/ekho/verbemo/issues/162)) ([710d1b4](https://github.com/ekho/verbemo/commit/710d1b4eee307b66b93f17858a24e219288f15d2))

## [0.32.1](https://github.com/ekho/verbemo/compare/verbemo-v0.32.0...verbemo-v0.32.1) (2026-12-17)

### Bug Fixes

* **macos:** убрать статус подключения Толка из меню в трее ([#161](https://github.com/ekho/verbemo/issues/161)) ([f3d6e7a](https://github.com/ekho/verbemo/commit/f3d6e7a8df1706ab0b9b291bfd0ca68194f4941e))

## [0.32.0](https://github.com/ekho/verbemo/compare/verbemo-v0.31.2...verbemo-v0.32.0) (2026-12-17)

### Features

* добавить вебхуки для событий встреч с повторами и журналом доставки ([#160](https://github.com/ekho/verbemo/issues/160)) ([19d5bc8](https://github.com/ekho/verbemo/commit/19d5bc895defce0983b173a6c4836654cc66fbf8)), closes [#159](https://github.com/ekho/verbemo/issues/159)

## [0.31.2](https://github.com/ekho/verbemo/compare/verbemo-v0.31.1...verbemo-v0.31.2) (2026-12-12)

### Bug Fixes

* **settings:** показать все события в редакторе действий ([#158](https://github.com/ekho/verbemo/issues/158)) ([53d7982](https://github.com/ekho/verbemo/commit/53d7982f253c04c6bde1f74a3873ff6d477eeaaa)), closes [#150](https://github.com/ekho/verbemo/issues/150)

## [0.31.1](https://github.com/ekho/verbemo/compare/verbemo-v0.31.0...verbemo-v0.31.1) (2026-12-12)

### Bug Fixes

* **settings:** добавить действия по событиям в меню настроек ([#157](https://github.com/ekho/verbemo/issues/157)) ([54b7c17](https://github.com/ekho/verbemo/commit/54b7c17ab297c1e7d2d0b8aba3ed11b611bb96f3)), closes [#150](https://github.com/ekho/verbemo/issues/150)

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

## [0.30.0](https://github.com/ekho/verbemo/compare/verbemo-v0.29.5...verbemo-v0.30.0) (2026-12-11)

### Features

* **meetings:** keep summary instructions across versions ([7ff3817](https://github.com/ekho/verbemo/commit/7ff381765d29e57275ac0364e65c157025a10a44))
* **playback:** add waveform trimming and versioned meeting fragments ([#146](https://github.com/ekho/verbemo/issues/146)) ([7aa3253](https://github.com/ekho/verbemo/commit/7aa3253266f954a5a67ea3b621bbbee77ff0091f))
* **playback:** create versioned fragments from the waveform ([9f813a2](https://github.com/ekho/verbemo/commit/9f813a2d53455c858ca264afeb7fca5394deebea))

## [0.29.5](https://github.com/ekho/verbemo/compare/verbemo-v0.29.4...verbemo-v0.29.5) (2026-12-10)

### Bug Fixes

* **recording:** discard short meetings on manual stop ([63ef398](https://github.com/ekho/verbemo/commit/63ef398cad1377fadd5275114f6520b1e3c99a15))

## [0.29.4](https://github.com/ekho/verbemo/compare/verbemo-v0.29.3...verbemo-v0.29.4) (2026-12-10)

### Bug Fixes

* **macos:** split automatic recordings when switching call apps ([a1c7203](https://github.com/ekho/verbemo/commit/a1c7203eec634a190920d6dfae9b5d1531c235d1))

## [0.29.3](https://github.com/ekho/verbemo/compare/verbemo-v0.29.2...verbemo-v0.29.3) (2026-12-05)

### Bug Fixes

* **macos:** release model verification buffers between chunks ([2db0750](https://github.com/ekho/verbemo/commit/2db0750cda6499a9c7fb221a74cac300ae7795ab))

## [0.29.2](https://github.com/ekho/verbemo/compare/verbemo-v0.29.1...verbemo-v0.29.2) (2026-12-02)

### Bug Fixes

* **macos:** run on_stop after diarization and summary ([f3f83f2](https://github.com/ekho/verbemo/commit/f3f83f2bbe1ef6c96b212a7be4b9ff38ac25318e))

## [0.29.1](https://github.com/ekho/verbemo/compare/verbemo-v0.29.0...verbemo-v0.29.1) (2026-12-01)

### Bug Fixes

* **macos:** stop automatic KTalk recording when the call ends ([#141](https://github.com/ekho/verbemo/issues/141)) ([6fb3965](https://github.com/ekho/verbemo/commit/6fb3965db8314c8b1f45de1ce1aac3a462f9ab08))

## [0.29.0](https://github.com/ekho/verbemo/compare/verbemo-v0.28.0...verbemo-v0.29.0) (2026-11-30)

### Features

* transcribe selected recording ranges and guide meeting summaries ([#140](https://github.com/ekho/verbemo/issues/140)) ([df4b540](https://github.com/ekho/verbemo/commit/df4b54021f2714699fa9b29380cf629171e9584f))

## [0.28.0](https://github.com/ekho/verbemo/compare/verbemo-v0.27.3...verbemo-v0.28.0) (2026-11-30)

### Features

* manage KTalk startup and show verified connection status ([#139](https://github.com/ekho/verbemo/issues/139)) ([645a35d](https://github.com/ekho/verbemo/commit/645a35d55b7d990d7b5e2cd66b4cbdeb301b0493))

## [0.27.3](https://github.com/ekho/verbemo/compare/verbemo-v0.27.2...verbemo-v0.27.3) (2026-11-30)

### Bug Fixes

* split automatic recordings when KTalk changes rooms ([#138](https://github.com/ekho/verbemo/issues/138)) ([b235165](https://github.com/ekho/verbemo/commit/b2351650aef1645e620bc895aea4a3d46247a938))

## [0.27.2](https://github.com/ekho/verbemo/compare/verbemo-v0.27.1...verbemo-v0.27.2) (2026-11-20)

### Bug Fixes

* **macos:** remove dangling Sparkle link from packaged apps ([#137](https://github.com/ekho/verbemo/issues/137)) ([7cd5d9d](https://github.com/ekho/verbemo/commit/7cd5d9d8f457547fbccc0e66e3c04c68d9fc5466))

## [0.27.1](https://github.com/ekho/verbemo/compare/verbemo-v0.27.0...verbemo-v0.27.1) (2026-11-20)

### Bug Fixes

* **macos:** stop and rearm recording between KTalk meetings ([62e54b8](https://github.com/ekho/verbemo/commit/62e54b818a768258a11322d9e5cdc074c7f22f43))
* **macos:** stop and rearm recording between KTalk meetings ([#135](https://github.com/ekho/verbemo/issues/135)) ([8ad8a66](https://github.com/ekho/verbemo/commit/8ad8a66c9936c7bafef94b8afb6d727ee95312e4))

## [0.27.0](https://github.com/ekho/verbemo/compare/verbemo-v0.26.0...verbemo-v0.27.0) (2026-11-19)

### Features

* **macos:** show captured KTalk participant tracks ([68f496f](https://github.com/ekho/verbemo/commit/68f496fa9bcd7861986d1b1c82b7b25020f2f3b0))
* **macos:** show captured KTalk participant tracks ([#134](https://github.com/ekho/verbemo/issues/134)) ([d4c5ed5](https://github.com/ekho/verbemo/commit/d4c5ed58227b30ee1ee86915b1f835dd727994a5)), closes [#122](https://github.com/ekho/verbemo/issues/122)

## [0.26.0](https://github.com/ekho/verbemo/compare/verbemo-v0.25.0...verbemo-v0.26.0) (2026-11-14)

### Features

* **macos:** add configurable recording cleanup ([b1e6592](https://github.com/ekho/verbemo/commit/b1e6592fbb22c93f3b8370ae48f662d13a879e74))
* **macos:** add configurable recording cleanup ([#133](https://github.com/ekho/verbemo/issues/133)) ([30193e2](https://github.com/ekho/verbemo/commit/30193e2b14968d6f72c45cc62251d599b2155955)), closes [#108](https://github.com/ekho/verbemo/issues/108)

## [0.25.0](https://github.com/ekho/verbemo/compare/verbemo-v0.24.1...verbemo-v0.25.0) (2026-11-14)

### Features

* **macos:** add bulk recording actions and merge ([#132](https://github.com/ekho/verbemo/issues/132)) ([fc661bb](https://github.com/ekho/verbemo/commit/fc661bb8230237bf7d817501cd0d8a9d9ce32be6)), closes [#106](https://github.com/ekho/verbemo/issues/106)
* **macos:** merge recordings without changing originals ([#107](https://github.com/ekho/verbemo/issues/107)) ([63bba51](https://github.com/ekho/verbemo/commit/63bba517ad09006855ceca607e1af960c1246d8d))
* **macos:** select and delete multiple recordings ([#106](https://github.com/ekho/verbemo/issues/106)) ([4fa560c](https://github.com/ekho/verbemo/commit/4fa560c093fcd64ec1887500053752517b883d8d))

## [0.24.1](https://github.com/ekho/verbemo/compare/verbemo-v0.24.0...verbemo-v0.24.1) (2026-11-14)

### Bug Fixes

* **macos:** display invitee names with email links ([#115](https://github.com/ekho/verbemo/issues/115)) ([e882e52](https://github.com/ekho/verbemo/commit/e882e52ae177856b385dfc3d86a89ae092ba0c99))
* **macos:** improve calendar context ([#131](https://github.com/ekho/verbemo/issues/131)) ([e435c83](https://github.com/ekho/verbemo/commit/e435c830e79439525af8e6925f2de60e3263a9f2))
* **macos:** position calendar events near recording time ([#116](https://github.com/ekho/verbemo/issues/116)) ([2c867de](https://github.com/ekho/verbemo/commit/2c867de1dbbcd0ae2ee1cf29cee36c1357718921))

## [0.24.0](https://github.com/ekho/verbemo/compare/verbemo-v0.23.7...verbemo-v0.24.0) (2026-11-14)

### Features

* **macos:** improve workspace interaction ([#130](https://github.com/ekho/verbemo/issues/130)) ([d4827f5](https://github.com/ekho/verbemo/commit/d4827f50193b832753c943dd82cf2d602702455f))
* **macos:** resize meeting details with mouse and keyboard ([#112](https://github.com/ekho/verbemo/issues/112)) ([8b1b30e](https://github.com/ekho/verbemo/commit/8b1b30ee0a43ae5f99c828b0fae12b93eec4f467))

### Bug Fixes

* **macos:** preserve meeting selection after stopping recording ([#123](https://github.com/ekho/verbemo/issues/123)) ([2f356c8](https://github.com/ekho/verbemo/commit/2f356c80a98438dc772f1b252bbe39f3b6240ee9))
* **macos:** reconcile library hover during scrolling ([#109](https://github.com/ekho/verbemo/issues/109)) ([0617c34](https://github.com/ekho/verbemo/commit/0617c34deb319b4ca05cf772f2f3ab764dd5fa55))

## [0.23.7](https://github.com/ekho/verbemo/compare/verbemo-v0.23.6...verbemo-v0.23.7) (2026-11-14)

### Bug Fixes

* **macos:** clarify processing status and diarization details ([#129](https://github.com/ekho/verbemo/issues/129)) ([6d4c1ec](https://github.com/ekho/verbemo/commit/6d4c1ec7e5165524d8677222316b7ef579b04b36))
* **macos:** distinguish processing stages in meeting icons ([#104](https://github.com/ekho/verbemo/issues/104)) ([f5f1bbd](https://github.com/ekho/verbemo/commit/f5f1bbd6b8ecc76ec29bdc967acaec3ed9c618e6))
* **macos:** group diarization details with the transcript ([#119](https://github.com/ekho/verbemo/issues/119)) ([a985db1](https://github.com/ekho/verbemo/commit/a985db188b0fa9f78dd46816f515d76d3ad6b02f))
* **macos:** show processing and summary action inside tabs ([#110](https://github.com/ekho/verbemo/issues/110)) ([666d43a](https://github.com/ekho/verbemo/commit/666d43a06a521047adbd19b4ca9359bab840a67e))

## [0.23.6](https://github.com/ekho/verbemo/compare/verbemo-v0.23.5...verbemo-v0.23.6) (2026-11-13)

### Bug Fixes

* **diarization:** explain retryable failures after recording ([#124](https://github.com/ekho/verbemo/issues/124)) ([67e3aa7](https://github.com/ekho/verbemo/commit/67e3aa7d03124eeaae6ecd3fc5ab3db071134f81))
* **macos:** clarify post-recording recovery and participant editing ([#128](https://github.com/ekho/verbemo/issues/128)) ([0ea8475](https://github.com/ekho/verbemo/commit/0ea84750552427a499383a76eefee4723acc1106)), closes [#124](https://github.com/ekho/verbemo/issues/124) [#125](https://github.com/ekho/verbemo/issues/125) [#124](https://github.com/ekho/verbemo/issues/124) [#125](https://github.com/ekho/verbemo/issues/125) [#126](https://github.com/ekho/verbemo/issues/126)
* **participants:** explain editing blocked by processing ([#126](https://github.com/ekho/verbemo/issues/126)) ([a2dfec8](https://github.com/ekho/verbemo/commit/a2dfec8520e561da7ded3c473222e36d7de4d0df))
* **summary:** show actual execution and blocking stages ([#125](https://github.com/ekho/verbemo/issues/125)) ([f425e98](https://github.com/ekho/verbemo/commit/f425e98b393be93b8ee9e1fbc09845a7feeeb144))

## [0.23.5](https://github.com/ekho/verbemo/compare/verbemo-v0.23.4...verbemo-v0.23.5) (2026-11-13)

### Bug Fixes

* **ui:** clarify transcript edit and playback controls ([#111](https://github.com/ekho/verbemo/issues/111)) ([8f6440d](https://github.com/ekho/verbemo/commit/8f6440d2896df90059a730b9c5a5594fd67a1f58))
* **ui:** compact the meeting inspector header ([#121](https://github.com/ekho/verbemo/issues/121)) ([8bd9006](https://github.com/ekho/verbemo/commit/8bd900668d78add64fe85b323c1de7557e0c0bc0))
* **ui:** distinguish processing labels from their values ([#120](https://github.com/ekho/verbemo/issues/120)) ([f425152](https://github.com/ekho/verbemo/commit/f4251527c6d7506f0aee2061c3c2af8642c0eeef))
* **ui:** place the library scrollbar at the pane edge ([#114](https://github.com/ekho/verbemo/issues/114)) ([d9139a5](https://github.com/ekho/verbemo/commit/d9139a5a7670f78bc8fa02ef21976fb2e39d4e10))
* **ui:** polish macOS Studio controls and spacing ([#127](https://github.com/ekho/verbemo/issues/127)) ([c12ad89](https://github.com/ekho/verbemo/commit/c12ad897aa246bd2b5428a12cd5ef1ba51822dfc)), closes [#105](https://github.com/ekho/verbemo/issues/105) [#111](https://github.com/ekho/verbemo/issues/111) [#113](https://github.com/ekho/verbemo/issues/113) [#114](https://github.com/ekho/verbemo/issues/114) [#117](https://github.com/ekho/verbemo/issues/117) [#118](https://github.com/ekho/verbemo/issues/118) [#120](https://github.com/ekho/verbemo/issues/120)
* **ui:** remove redundant library heading ([#105](https://github.com/ekho/verbemo/issues/105)) ([2ae8914](https://github.com/ekho/verbemo/commit/2ae8914b190eff757b4a6828fe9ef6b63b65a69e))
* **ui:** reuse Studio styling for native inputs ([#117](https://github.com/ekho/verbemo/issues/117)) ([e648643](https://github.com/ekho/verbemo/commit/e648643dab2f450d6c6a9c43ddfb7529bac61caf))
* **ui:** tighten calendar heading and frame event results ([#118](https://github.com/ekho/verbemo/issues/118)) ([21c20bd](https://github.com/ekho/verbemo/commit/21c20bd5a6fa685bdcc69d6025f68cfe670ca3ef))
* **ui:** unify Studio workspace dividers ([#113](https://github.com/ekho/verbemo/issues/113)) ([ceaa7aa](https://github.com/ekho/verbemo/commit/ceaa7aad53f0ee1b2125139d6bfd98d065b03af8))

## [0.23.4](https://github.com/ekho/verbemo/compare/verbemo-v0.23.3...verbemo-v0.23.4) (2026-11-13)

### Bug Fixes

* **ui:** remove settings section names from the toolbar ([#103](https://github.com/ekho/verbemo/issues/103)) ([0d0026c](https://github.com/ekho/verbemo/commit/0d0026c5b1de292e514f490f73520187bf379884))

## [0.23.3](https://github.com/ekho/verbemo/compare/verbemo-v0.23.2...verbemo-v0.23.3) (2026-11-13)

### Bug Fixes

* **macos:** preserve preview signing identity across updates ([#102](https://github.com/ekho/verbemo/issues/102)) ([f0563e6](https://github.com/ekho/verbemo/commit/f0563e6dd4152fc06437219276526198809fe033))

## [0.23.2](https://github.com/ekho/verbemo/compare/verbemo-v0.23.1...verbemo-v0.23.2) (2026-11-13)

### Bug Fixes

* **macos:** expose KTalk Accessibility permission ([#99](https://github.com/ekho/verbemo/issues/99)) ([385934d](https://github.com/ekho/verbemo/commit/385934d113d10b73b10f96d8ca8ab438165e7cf8))
* **release:** avoid buffering release assets during versioning ([#100](https://github.com/ekho/verbemo/issues/100)) ([d0fea92](https://github.com/ekho/verbemo/commit/d0fea92e301f113df9932d3c5c9fb4acf0b218b8))

## [0.23.1](https://github.com/ekho/verbemo/compare/verbemo-v0.23.0...verbemo-v0.23.1) (2026-11-13)

### Bug Fixes

* **ktalk:** recognize unnamed calls and restore recording fallback ([#98](https://github.com/ekho/verbemo/issues/98)) ([be05726](https://github.com/ekho/verbemo/commit/be05726b01fb142ee450678c00bc4eaf805ccd2e))

## [0.23.0](https://github.com/ekho/verbemo/compare/verbemo-v0.22.0...verbemo-v0.23.0) (2026-11-12)

### Features

* **ktalk:** record and transcribe participant audio directly ([#96](https://github.com/ekho/verbemo/issues/96)) ([fe27a85](https://github.com/ekho/verbemo/commit/fe27a853ad7a95e41098439750875fd14d6b8690))

## [0.22.0](https://github.com/ekho/verbemo/compare/verbemo-v0.21.3...verbemo-v0.22.0) (2026-11-12)

### Features

* **mac:** integrate KTalk calls with microphone gating ([#95](https://github.com/ekho/verbemo/issues/95)) ([99bdcfd](https://github.com/ekho/verbemo/commit/99bdcfd70eac61036721db8d7be89cafc62bf176))

## [0.21.3](https://github.com/ekho/verbemo/compare/verbemo-v0.21.2...verbemo-v0.21.3) (2026-11-11)

### Bug Fixes

* **calendar:** sort attendees and match one-to-one speakers ([#94](https://github.com/ekho/verbemo/issues/94)) ([2e6d89d](https://github.com/ekho/verbemo/commit/2e6d89dcea90426d3fe0b40be267d61ca4658db3))

## [0.21.2](https://github.com/ekho/verbemo/compare/verbemo-v0.21.1...verbemo-v0.21.2) (2026-11-11)

### Bug Fixes

* **mac:** preserve line breaks in Markdown summaries ([#93](https://github.com/ekho/verbemo/issues/93)) ([8544710](https://github.com/ekho/verbemo/commit/8544710564ca2becdf0ddeb4d4c8c2304fa5620f))

## [0.21.1](https://github.com/ekho/verbemo/compare/verbemo-v0.21.0...verbemo-v0.21.1) (2026-11-10)

### Bug Fixes

* **mac:** recover silent or stalled system audio ([#92](https://github.com/ekho/verbemo/issues/92)) ([4a55b79](https://github.com/ekho/verbemo/commit/4a55b79dca117ed704dd7fa03812034f03e65155))

## [0.21.0](https://github.com/ekho/verbemo/compare/verbemo-v0.20.4...verbemo-v0.21.0) (2026-11-04)

### Features

* **mac:** check for Preview updates in About ([#91](https://github.com/ekho/verbemo/issues/91)) ([f222f22](https://github.com/ekho/verbemo/commit/f222f221aed90f9cac4dd0a9032ca3bb1ce1bf0e))

## [0.20.4](https://github.com/ekho/verbemo/compare/verbemo-v0.20.3...verbemo-v0.20.4) (2026-11-04)

### Bug Fixes

* **mac:** hide generic work status message ([#90](https://github.com/ekho/verbemo/issues/90)) ([76fbd7a](https://github.com/ekho/verbemo/commit/76fbd7acd74b610f285203bd16e5c5c61a59c345))

## [0.20.3](https://github.com/ekho/verbemo/compare/verbemo-v0.20.2...verbemo-v0.20.3) (2026-11-04)

### Bug Fixes

* **mac:** show system audio test history without implying access ([#89](https://github.com/ekho/verbemo/issues/89)) ([6b598cc](https://github.com/ekho/verbemo/commit/6b598cce164fef059b78c5986facf420a8bcb8c9))

## [0.20.2](https://github.com/ekho/verbemo/compare/verbemo-v0.20.1...verbemo-v0.20.2) (2026-11-04)

### Bug Fixes

* **mac:** position the first-launch guide in the Preview DMG ([#88](https://github.com/ekho/verbemo/issues/88)) ([c5601cb](https://github.com/ekho/verbemo/commit/c5601cbb88a019ff2bc785651068cff225906d3b))

## [0.20.1](https://github.com/ekho/verbemo/compare/verbemo-v0.20.0...verbemo-v0.20.1) (2026-11-04)

### Bug Fixes

* **mac:** include first-launch instructions in the preview DMG ([7ba4f90](https://github.com/ekho/verbemo/commit/7ba4f90c4a56f75d2819a59c7d3e40afa81467a0))
* **mac:** make activity warnings actionable ([#86](https://github.com/ekho/verbemo/issues/86)) ([3c4df0e](https://github.com/ekho/verbemo/commit/3c4df0ef156da59885c3fca38e539d23566f4a92))

## [0.20.0](https://github.com/ekho/verbemo/compare/verbemo-v0.19.1...verbemo-v0.20.0) (2026-11-04)

### Features

* **mac:** add a task queue popover ([e531c11](https://github.com/ekho/verbemo/commit/e531c118382fd2ca55869116b3e70d739d68326a))

## [0.19.1](https://github.com/ekho/verbemo/compare/verbemo-v0.19.0...verbemo-v0.19.1) (2026-11-04)

### Bug Fixes

* **mac:** focus the window when switching via the Dock ([#83](https://github.com/ekho/verbemo/issues/83)) ([3dc7044](https://github.com/ekho/verbemo/commit/3dc7044dcfd99c6d58293b973e151f91994b617a))

## [0.19.0](https://github.com/ekho/verbemo/compare/verbemo-v0.18.3...verbemo-v0.19.0) (2026-11-04)

### Features

* redesign the activity status bar ([#82](https://github.com/ekho/verbemo/issues/82)) ([52681c1](https://github.com/ekho/verbemo/commit/52681c1d4cc2153e6aa4083779cc8bcc62bb9d37))

## [0.18.3](https://github.com/ekho/verbemo/compare/verbemo-v0.18.2...verbemo-v0.18.3) (2026-11-02)

### Bug Fixes

* **mac:** keep the Dock icon when the menu bar icon is hidden ([#80](https://github.com/ekho/verbemo/issues/80)) ([659a45b](https://github.com/ekho/verbemo/commit/659a45b584b342b328324ed8a7bb878b485fb687))

## [0.18.2](https://github.com/ekho/verbemo/compare/verbemo-v0.18.1...verbemo-v0.18.2) (2026-11-02)

### Bug Fixes

* **mac:** honor menu bar and Dock settings for window buttons ([#81](https://github.com/ekho/verbemo/issues/81)) ([ed8b143](https://github.com/ekho/verbemo/commit/ed8b14316d82208b2abdc6927f4b8643915b9515))

## [0.18.1](https://github.com/ekho/verbemo/compare/verbemo-v0.18.0...verbemo-v0.18.1) (2026-11-02)

### Bug Fixes

* **mac:** refine recording workspace and Dock minimization ([c2ae90c](https://github.com/ekho/verbemo/commit/c2ae90ce2e44d2c46a7e0446a8f7a07c6ad41e0c))
* **mac:** refine recording workspace and Dock minimization ([#79](https://github.com/ekho/verbemo/issues/79)) ([7f8284e](https://github.com/ekho/verbemo/commit/7f8284e2e888006d463215ddf8be6e754293acd9))

## [0.18.0](https://github.com/ekho/verbemo/compare/verbemo-v0.17.2...verbemo-v0.18.0) (2026-11-01)

### Features

* **mac:** deliver Studio workspace and library search ([#78](https://github.com/ekho/verbemo/issues/78)) ([6be1c40](https://github.com/ekho/verbemo/commit/6be1c40d216befd7addfdf9a0acc47e8a1d94011)), closes [#67](https://github.com/ekho/verbemo/issues/67) [#74](https://github.com/ekho/verbemo/issues/74)
* **search:** integrate cancellable library queries ([681a105](https://github.com/ekho/verbemo/commit/681a10512ebc91f7575c75710912cde3cf18d127))
* **search:** search current library artifacts ([97103b8](https://github.com/ekho/verbemo/commit/97103b884caad72cee1e58d69da8497b740d5dc4))
* **ui:** apply Studio settings components ([3abbca6](https://github.com/ekho/verbemo/commit/3abbca6a671d1e1dfbb2373922cf54d9d11ca117))
* **ui:** organize Studio settings navigation ([1d62905](https://github.com/ekho/verbemo/commit/1d62905494b8bc0979bea4187a81f4fa344d1fab))
* **ui:** refine Studio result actions and notices ([c2afa7d](https://github.com/ekho/verbemo/commit/c2afa7db56ca060d8a4ed6015ac4d3b89da90cf9))
* **ui:** reveal contextual library search results ([b6ee212](https://github.com/ekho/verbemo/commit/b6ee212c444589d6b5b709b32f4bf5901ae1a794))
* **ux:** add text matcher for Studio native pilot ([5839a7a](https://github.com/ekho/verbemo/commit/5839a7a23eab08154e630d8a1720fdb8aa551c1a))
* **ux:** compact transcript and speaker assignment ([e4a9939](https://github.com/ekho/verbemo/commit/e4a9939c38265b5b2d4d021929eebc78966fc6cc))
* **ux:** host Studio header and resizable library ([0e18c47](https://github.com/ekho/verbemo/commit/0e18c47146db5224d6dfa64c50569f1157632323))
* **ux:** preserve version-scoped meeting search context ([2067601](https://github.com/ekho/verbemo/commit/206760175b5ab676ca6413d5cf73fa1155f7f1b9))

### Bug Fixes

* **mac:** keep concurrent status messages readable ([3790ece](https://github.com/ekho/verbemo/commit/3790ecef349581cd1254530f9335807f0bfef70f))
* **mac:** keep import errors readable in compact windows ([8ed784c](https://github.com/ekho/verbemo/commit/8ed784cf5568b343ddeb5ae516348d956d5bb027))
* **mac:** keep import status from stretching the workspace ([665fc5e](https://github.com/ekho/verbemo/commit/665fc5e6e04ed1ddb6f44b64b11571b5703e3a07))
* **mac:** lay out transcript rows before positioning cells ([700b544](https://github.com/ekho/verbemo/commit/700b544424bb36a7a767f67bdc46fc4c160cb317))
* **mac:** move service messages into the status bar ([148ec84](https://github.com/ekho/verbemo/commit/148ec84101f7f3eda81407cb4b0da34e4c543b78))
* **mac:** route playback and search messages to the status bar ([f7281ea](https://github.com/ekho/verbemo/commit/f7281ead7f69222d56113f9fae7361206445a867))
* **search:** preserve reading context and exclude stale summaries ([6247717](https://github.com/ekho/verbemo/commit/624771763a1deafaafef9ad9026481f9b559d13f))
* **search:** retain archived context while settings are open ([e7b8ca2](https://github.com/ekho/verbemo/commit/e7b8ca205df4fe88139fe9775d2afbd0e2e06cb4))
* **ui:** align library filters and expose status icons ([10335b6](https://github.com/ekho/verbemo/commit/10335b6d4f63bf064ca5a77fc5b8144042c6bcb6))
* **ui:** align long transcript rows using native text metrics ([a05ced2](https://github.com/ekho/verbemo/commit/a05ced2a689947f469ad33fd068f85a0a33ccaf5))
* **ui:** bound search snippets to two visible lines ([d738306](https://github.com/ekho/verbemo/commit/d738306edd2897536b6c0b9c6258393c5347c852))
* **ui:** complete Studio action entry points ([a8d4d75](https://github.com/ekho/verbemo/commit/a8d4d75d09478d88d5891f276e3059510f4df38f))
* **ui:** distinguish transcript speakers with row colors ([fcf7567](https://github.com/ekho/verbemo/commit/fcf75673a74c85f1354109fa4b5613629ef65157))
* **ui:** draw transcript separators only for actual utterances ([48898f5](https://github.com/ekho/verbemo/commit/48898f5054839b1179ffcc7ed16f2849c43c322a))
* **ui:** expose native participant disclosure element ([71e6284](https://github.com/ekho/verbemo/commit/71e6284b9637fcd33471b9131eb6b986d1fb23f7))
* **ui:** honor explicit calendar titles for new recordings ([f1dcbeb](https://github.com/ekho/verbemo/commit/f1dcbebe3effc6383ab3313042b364dd9c4b4c1a))
* **ui:** inset version text inside its border ([d288a8b](https://github.com/ekho/verbemo/commit/d288a8b1a9320446891c9983cb530740c10853cd))
* **ui:** keep meeting actions in meeting headers ([2dc1409](https://github.com/ekho/verbemo/commit/2dc140937789f49dd132996b2395822715fcab91))
* **ui:** keep primary actions in the shared window header ([a1a0473](https://github.com/ekho/verbemo/commit/a1a047396e79e9973c0323f3ce2b50184fdf02f2))
* **ui:** keep transcript backgrounds fitted on resize ([bc66c20](https://github.com/ekho/verbemo/commit/bc66c20804e81c9b0e62016303cfa61aac7f108b))
* **ui:** let native split controller manage library collapse ([37566c5](https://github.com/ekho/verbemo/commit/37566c576d9db1c7ed96e95ae8a7632b2e68f5a9))
* **ui:** match the library sidebar to the Studio layout ([4c0d28d](https://github.com/ekho/verbemo/commit/4c0d28d5d3ec3a59eae5055ccf3c759a14a312b4))
* **ui:** preserve native participant field accessibility ([7ba93a8](https://github.com/ekho/verbemo/commit/7ba93a845217e723f4b833ae58f48025539d645b))
* **ui:** preserve recording title when unlinking calendar event ([7d06295](https://github.com/ekho/verbemo/commit/7d0629566f1d39faf4e20b05c48e6e7335061243))
* **ui:** preserve Studio result control availability ([ef6c3a3](https://github.com/ekho/verbemo/commit/ef6c3a383b3ca02d78ad444f96c2b7b00ef88f9f))
* **ui:** recalculate transcript heights after scrollbar layout ([95b82d1](https://github.com/ekho/verbemo/commit/95b82d13225c2b177c9123696abd8e5b637b2c5e))
* **ui:** refresh settings after About navigation ([48efd34](https://github.com/ekho/verbemo/commit/48efd34b5835cb57d982ee3a72dbd807ad661965))
* **ui:** restore transcript reading position after layout ([dbcaa7b](https://github.com/ekho/verbemo/commit/dbcaa7b34c30b7b9a99ac6aba2d0cd79a880a65e))
* **ui:** retain accessible editing with participant menus ([1b9697b](https://github.com/ekho/verbemo/commit/1b9697b0575c1d0062a54d44e4aa37fbaf169d5d))
* **ui:** simplify processing actions to proportional icons ([9a66902](https://github.com/ekho/verbemo/commit/9a66902f261dfd189c0d5d323e4c87975b697e88))
* **ui:** stabilize participant fields and fit full choices ([607046c](https://github.com/ekho/verbemo/commit/607046c816207be1b62a4334e0576a29f49b49f8))
* **ui:** tighten transcript layout and distinguish speaker badges ([f0c2be6](https://github.com/ekho/verbemo/commit/f0c2be6101494690bc6c00c2401a351b18db1607))
* **ui:** unify search and version control styling ([49a1af8](https://github.com/ekho/verbemo/commit/49a1af82a959fefe90a28ea31f93ef755dad41f5))
* **ux:** clamp reading offset when utterances shrink ([a6ebf05](https://github.com/ekho/verbemo/commit/a6ebf0577a3de494efbebc506554ba2236dca171))
* **ux:** collapse hidden library divider geometry ([b2fbfec](https://github.com/ekho/verbemo/commit/b2fbfec2b41a5f82619d82983475f57be9a6ffe4))
* **ux:** hide collapsed library divider drawing ([eef804e](https://github.com/ekho/verbemo/commit/eef804e9cf8beb310ce9794b4825600b06ba050b))
* **ux:** preserve aliases and invalidate stale search context ([109a039](https://github.com/ekho/verbemo/commit/109a03905907e47ca1c41f2bd77720adc1168a5a))
* **ux:** preserve native resize and editor interactions ([ad12a31](https://github.com/ekho/verbemo/commit/ad12a31052351cf153e1e00c265fed7e13c39d67))
* **ux:** restore speaker focus after controller read-back ([8b1f1b2](https://github.com/ekho/verbemo/commit/8b1f1b2e186cce7812c0d7988e439b2c498dd0ff))
* **ux:** retain text selection and speaker drafts on refresh ([5f37c32](https://github.com/ekho/verbemo/commit/5f37c3261033bd6c80f176d5366aa0479dcc79c0))
* **ux:** route meeting find through both keyboard layouts ([2bccea7](https://github.com/ekho/verbemo/commit/2bccea76261b9fa7bec662d887eb9abe4af9b49a))
* **ux:** settle editor focus and refresh busy availability ([1835cd7](https://github.com/ekho/verbemo/commit/1835cd7d7417f94373d643363cb99270625a492d))

## [0.17.2](https://github.com/ekho/verbemo/compare/verbemo-v0.17.1...verbemo-v0.17.2) (2026-10-29)

### Bug Fixes

* **macos:** clear retired dropdown accessibility parents ([c0ad0a2](https://github.com/ekho/verbemo/commit/c0ad0a23d71d669f3a6bb474be661022cb13efbf))

## [0.17.1](https://github.com/ekho/verbemo/compare/verbemo-v0.17.0...verbemo-v0.17.1) (2026-10-29)

### Bug Fixes

* **macos:** defer speaker assignment until dropdown dismissal ([#65](https://github.com/ekho/verbemo/issues/65)) ([3844280](https://github.com/ekho/verbemo/commit/3844280d5158a111c864e19a22aaeea63c06d2c0))

## [0.17.0](https://github.com/ekho/verbemo/compare/verbemo-v0.16.1...verbemo-v0.17.0) (2026-10-29)

### Features

* **mcp:** add native meeting access (Windows experimental) ([#64](https://github.com/ekho/verbemo/issues/64)) ([0558d99](https://github.com/ekho/verbemo/commit/0558d998125dfb45aae03137b5e519b120cb9e27))

## [0.16.1](https://github.com/ekho/verbemo/compare/verbemo-v0.16.0...verbemo-v0.16.1) (2026-10-28)

### Bug Fixes

* **macos:** compact summary dialog and show background activity ([#62](https://github.com/ekho/verbemo/issues/62)) ([4988eb2](https://github.com/ekho/verbemo/commit/4988eb2c4dfc15a531254bce17c045c6319b802a))

## [0.16.0](https://github.com/ekho/verbemo/compare/verbemo-v0.15.3...verbemo-v0.16.0) (2026-10-27)

### Features

* **macos:** add branded Journal DMG packaging ([#60](https://github.com/ekho/verbemo/issues/60)) ([b66e428](https://github.com/ekho/verbemo/commit/b66e428f1c4917d2cb45da6e47e77a214fc467eb)), closes [#48](https://github.com/ekho/verbemo/issues/48)

## [0.15.3](https://github.com/ekho/verbemo/compare/verbemo-v0.15.2...verbemo-v0.15.3) (2026-10-27)

### Bug Fixes

* **macos:** preserve window width and keep tests unobtrusive ([#59](https://github.com/ekho/verbemo/issues/59)) ([d332bad](https://github.com/ekho/verbemo/commit/d332badb8c226d9cb8f23eced620213d7509f214))

## [0.15.2](https://github.com/ekho/verbemo/compare/verbemo-v0.15.1...verbemo-v0.15.2) (2026-10-27)

### Bug Fixes

* **macos:** reorder and align tray menu items ([#58](https://github.com/ekho/verbemo/issues/58)) ([9e1c25c](https://github.com/ekho/verbemo/commit/9e1c25c62587ac8e9547b7c148d9b46c836bf54a))

## [0.15.1](https://github.com/ekho/verbemo/compare/verbemo-v0.15.0...verbemo-v0.15.1) (2026-10-26)

### Bug Fixes

* **macos:** reflect calendar selection in auto-record status ([#56](https://github.com/ekho/verbemo/issues/56)) ([f082549](https://github.com/ekho/verbemo/commit/f082549bd16bcbf076f2d0de6d1e68f5129a6854))

## [0.15.0](https://github.com/ekho/verbemo/compare/verbemo-v0.14.0...verbemo-v0.15.0) (2026-10-26)

### Features

* **ui:** add cross-platform activity status bars ([#55](https://github.com/ekho/verbemo/issues/55)) ([3f03d3f](https://github.com/ekho/verbemo/commit/3f03d3f3a928c4ad10ff5f81b8eed74b37ad5cb4))

## [0.14.0](https://github.com/ekho/verbemo/compare/verbemo-v0.13.0...verbemo-v0.14.0) (2026-10-26)

### Features

* **macos:** choose calendars in setup and settings ([#54](https://github.com/ekho/verbemo/issues/54)) ([7fd1850](https://github.com/ekho/verbemo/commit/7fd18507ccd5d9a1fe40d364de3850948a9abcd6))

## [0.13.0](https://github.com/ekho/verbemo/compare/verbemo-v0.12.1...verbemo-v0.13.0) (2026-10-26)

### Features

* support multiple calendar email addresses ([#53](https://github.com/ekho/verbemo/issues/53)) ([e100187](https://github.com/ekho/verbemo/commit/e1001873fec9f8608baae8c91509d0ba6e0fdeb4))

## [0.12.1](https://github.com/ekho/verbemo/compare/verbemo-v0.12.0...verbemo-v0.12.1) (2026-10-26)

### Bug Fixes

* **macos:** use record icon to resume tray recording ([#52](https://github.com/ekho/verbemo/issues/52)) ([20f8c9c](https://github.com/ekho/verbemo/commit/20f8c9cc759678b626483d7de66313610a0ef913))

## [0.12.0](https://github.com/ekho/verbemo/compare/verbemo-v0.11.2...verbemo-v0.12.0) (2026-10-23)

### Features

* restore participant assignment workspace ([#51](https://github.com/ekho/verbemo/issues/51)) ([3085896](https://github.com/ekho/verbemo/commit/3085896dc47ed9137e0fe48afd83c61eedfe2a8e))

## [0.11.2](https://github.com/ekho/verbemo/compare/verbemo-v0.11.1...verbemo-v0.11.2) (2026-10-23)

### Bug Fixes

* **macos:** polish meeting navigation and recording controls ([#50](https://github.com/ekho/verbemo/issues/50)) ([6e07e82](https://github.com/ekho/verbemo/commit/6e07e82325808bdf33bbd61a55873ce2c939fe4a))

## [0.11.1](https://github.com/ekho/verbemo/compare/verbemo-v0.11.0...verbemo-v0.11.1) (2026-10-23)

### Bug Fixes

* **macos:** reduce transcript phrase spacing ([#49](https://github.com/ekho/verbemo/issues/49)) ([fda9612](https://github.com/ekho/verbemo/commit/fda9612a6cca1f65d44580a6bd528e58bea14340))

## [0.11.0](https://github.com/ekho/verbemo/compare/verbemo-v0.10.0...verbemo-v0.11.0) (2026-10-23)

### Features

* **macos:** coordinate safe quit and Journal cancellation ([#47](https://github.com/ekho/verbemo/issues/47)) ([8865d66](https://github.com/ekho/verbemo/commit/8865d660e052c24261f53edeca499efa4595e480)), closes [#10](https://github.com/ekho/verbemo/issues/10) [#7](https://github.com/ekho/verbemo/issues/7) [#30](https://github.com/ekho/verbemo/issues/30)

## [0.10.0](https://github.com/ekho/verbemo/compare/verbemo-v0.9.1...verbemo-v0.10.0) (2026-10-23)

### Features

* **macos:** own and cancel background processing operations ([#45](https://github.com/ekho/verbemo/issues/45)) ([4e37594](https://github.com/ekho/verbemo/commit/4e37594588140ec1e5dc67d292506c85691f3e3e)), closes [#7](https://github.com/ekho/verbemo/issues/7) [#42](https://github.com/ekho/verbemo/issues/42)

## [0.9.1](https://github.com/ekho/verbemo/compare/verbemo-v0.9.0...verbemo-v0.9.1) (2026-10-22)

### Bug Fixes

* **macos:** give dialogs clear headings and the app theme ([#46](https://github.com/ekho/verbemo/issues/46)) ([a6e7651](https://github.com/ekho/verbemo/commit/a6e7651cc3ab48cc7407c0b431191d9c6012645b))

## [0.9.0](https://github.com/ekho/verbemo/compare/verbemo-v0.8.1...verbemo-v0.9.0) (2026-10-22)

### Features

* **macos:** choose diarization per retranscription job ([#43](https://github.com/ekho/verbemo/issues/43)) ([3065f65](https://github.com/ekho/verbemo/commit/3065f65ced52223d634522281ec3f04ba0adf1ef)), closes [#29](https://github.com/ekho/verbemo/issues/29)

## [0.8.1](https://github.com/ekho/verbemo/compare/verbemo-v0.8.0...verbemo-v0.8.1) (2026-10-22)

### Bug Fixes

* **macos:** avoid full refresh when switching settings tabs ([#44](https://github.com/ekho/verbemo/issues/44)) ([2929a4f](https://github.com/ekho/verbemo/commit/2929a4f9b28657f2715ec9f6d7779ccbe530d1cf))

## [0.8.0](https://github.com/ekho/verbemo/compare/verbemo-v0.7.3...verbemo-v0.8.0) (2026-10-22)

### Features

* **macos:** simplify the tray menu ([#41](https://github.com/ekho/verbemo/issues/41)) ([f3700a4](https://github.com/ekho/verbemo/commit/f3700a47d8e629bb96441f8b4c132edf2e779583))

## [0.7.3](https://github.com/ekho/verbemo/compare/verbemo-v0.7.2...verbemo-v0.7.3) (2026-10-22)

### Bug Fixes

* **calendar:** render agenda HTML on macOS and Windows ([#40](https://github.com/ekho/verbemo/issues/40)) ([fffb5ff](https://github.com/ekho/verbemo/commit/fffb5ff62864ab1afd394a69d29562e25f92bbf5))

## [0.7.2](https://github.com/ekho/verbemo/compare/verbemo-v0.7.1...verbemo-v0.7.2) (2026-10-22)

### Bug Fixes

* **macos:** keep Dock icon while the workspace is open ([#39](https://github.com/ekho/verbemo/issues/39)) ([11154c9](https://github.com/ekho/verbemo/commit/11154c9422bd52a20ab56e3ec98d967f222c5340))

## [0.7.1](https://github.com/ekho/verbemo/compare/verbemo-v0.7.0...verbemo-v0.7.1) (2026-10-22)

### Bug Fixes

* **calendar:** fully link matched events when recording starts ([3d88b80](https://github.com/ekho/verbemo/commit/3d88b8091156834285f3ee18662bcad8922104dc))
* **calendar:** fully link matched events when recording starts ([#38](https://github.com/ekho/verbemo/issues/38)) ([6c2ae90](https://github.com/ekho/verbemo/commit/6c2ae901f90207513cd4d73548b36406ddd15f0d))

## [0.7.0](https://github.com/ekho/verbemo/compare/verbemo-v0.6.3...verbemo-v0.7.0) (2026-10-22)

### Features

* **summary:** choose a provider for one regeneration ([e2ed165](https://github.com/ekho/verbemo/commit/e2ed165fb500ca1f4054b1408b7cc5e063fcae67))
* **summary:** choose a provider for one regeneration ([#36](https://github.com/ekho/verbemo/issues/36)) ([14476f3](https://github.com/ekho/verbemo/commit/14476f33dc5350c30b6d3413133123985a3dee90)), closes [#8](https://github.com/ekho/verbemo/issues/8)

### Bug Fixes

* **macos:** retry failed post-processing and clarify CLI errors ([fc0b8f0](https://github.com/ekho/verbemo/commit/fc0b8f0ac514ce80678331e7a463e4d771dd602a)), closes [#20](https://github.com/ekho/verbemo/issues/20)
* **summary:** reconcile one-run choices with manual retries ([60798e2](https://github.com/ekho/verbemo/commit/60798e2ca9a1a9e1cf39c9749cf394125885dabc)), closes [#8](https://github.com/ekho/verbemo/issues/8)

## [0.6.3](https://github.com/ekho/verbemo/compare/verbemo-v0.6.2...verbemo-v0.6.3) (2026-10-22)

### Bug Fixes

* **macos:** retry failed processing and clarify CLI errors ([#37](https://github.com/ekho/verbemo/issues/37)) ([1e90d99](https://github.com/ekho/verbemo/commit/1e90d99f1daa36e3d8dedab0618348b809afbede))

## [0.6.2](https://github.com/ekho/verbemo/compare/verbemo-v0.6.1...verbemo-v0.6.2) (2026-10-22)

### Bug Fixes

* **calendar:** update inherited meeting title when event changes ([1666ab5](https://github.com/ekho/verbemo/commit/1666ab5dbbd2ffee0c91f44877198fa7705cb1c3))

## [0.6.1](https://github.com/ekho/verbemo/compare/verbemo-v0.6.0...verbemo-v0.6.1) (2026-10-22)

### Bug Fixes

* **llm:** disable Hindsight hooks for meeting CLI calls ([e072b43](https://github.com/ekho/verbemo/commit/e072b43b934be8c49624f22955e6a16cfed19cb0))

## [0.6.0](https://github.com/ekho/verbemo/compare/verbemo-v0.5.1...verbemo-v0.6.0) (2026-10-22)

### Features

* **windows:** port the Journal workspace design ([f1113d0](https://github.com/ekho/verbemo/commit/f1113d004a0b0a2daf2232904fd8ecbe7aa01405))

## [0.5.1](https://github.com/ekho/verbemo/compare/verbemo-v0.5.0...verbemo-v0.5.1) (2026-10-21)

### Bug Fixes

* **macos:** cap OpenAI upload duration and isolate slice caches ([#32](https://github.com/ekho/verbemo/issues/32)) ([c65eed5](https://github.com/ekho/verbemo/commit/c65eed51b095110430a9c99faad7a04c4ebadbbb)), closes [gsamat/amanu#18](https://github.com/gsamat/amanu/issues/18) [#6](https://github.com/ekho/verbemo/issues/6)

## [0.5.0](https://github.com/ekho/verbemo/compare/verbemo-v0.4.0...verbemo-v0.5.0) (2026-10-21)

### Features

* **macos:** show real microphone and system audio levels ([#33](https://github.com/ekho/verbemo/issues/33)) ([dfc9cbd](https://github.com/ekho/verbemo/commit/dfc9cbd51d0e0f45fefe6332951a25330f7073df)), closes [#26](https://github.com/ekho/verbemo/issues/26)

## [0.4.0](https://github.com/ekho/verbemo/compare/verbemo-v0.3.1...verbemo-v0.4.0) (2026-10-21)

### Features

* **macos:** introduce Journal, shared Nemotron ASR and calendar selection ([#31](https://github.com/ekho/verbemo/issues/31)) ([e3fb712](https://github.com/ekho/verbemo/commit/e3fb7120d1375c15f31ba8e139cbd461a8c0f537)), closes [#27](https://github.com/ekho/verbemo/issues/27)

## [0.3.1](https://github.com/ekho/verbemo/compare/verbemo-v0.3.0...verbemo-v0.3.1) (2026-10-21)

### Bug Fixes

* **macos:** finish unified workspace UX ([c273958](https://github.com/ekho/verbemo/commit/c273958b1d215bb15304b2a7648f6679048bb254)), closes [#24](https://github.com/ekho/verbemo/issues/24)
* **macos:** finish unified workspace UX ([#25](https://github.com/ekho/verbemo/issues/25)) ([c3a7743](https://github.com/ekho/verbemo/commit/c3a7743599230ef3dc8ea655f62202820e23b854)), closes [#24](https://github.com/ekho/verbemo/issues/24)

## [0.3.0](https://github.com/ekho/verbemo/compare/verbemo-v0.2.3...verbemo-v0.3.0) (2026-10-20)

### Features

* add Windows meeting cards and unified guarded actions ([7473682](https://github.com/ekho/verbemo/commit/7473682bcfbf0be10eb0cfd2f4d7cb3a0861428a))
* finish native recording states and preserve settings edits ([df482cd](https://github.com/ekho/verbemo/commit/df482cdddd0d5609466a1354b19ed8cf9c9cd08c))
* guard meeting actions and regenerate summaries safely ([d1041b3](https://github.com/ekho/verbemo/commit/d1041b3bdf8a9785a2f201466b11fc338047248b)), closes [#21](https://github.com/ekho/verbemo/issues/21)
* guard Windows meeting actions and regenerate summaries safely ([2ef45c5](https://github.com/ekho/verbemo/commit/2ef45c50c9ca336461a1571223227fa9e84dc00f))
* host meetings and settings in one macOS window ([db5672c](https://github.com/ekho/verbemo/commit/db5672cbf571e43c06f8b346ad54974f3420ed47)), closes [#21](https://github.com/ekho/verbemo/issues/21)
* keep recording controls and live text in the shared workspace ([46169ef](https://github.com/ekho/verbemo/commit/46169ef12f0e86844e67d7e16d92f6aecbeb672c)), closes [#21](https://github.com/ekho/verbemo/issues/21)
* manage Windows models and map saved calendar participants ([b485451](https://github.com/ekho/verbemo/commit/b48545162490554ccfe546ddcbad04df4869dbcf))
* organize macOS settings by task and support app themes ([1c7c5c0](https://github.com/ekho/verbemo/commit/1c7c5c02b96e510650e5f90fd3214daaef25d8a3))
* partition Windows settings and persist app theme and live titles ([b5dc3da](https://github.com/ekho/verbemo/commit/b5dc3dadd6402e6715771415da9bef750f90a648))
* preserve calendar context and map participants per transcript version ([848bf90](https://github.com/ekho/verbemo/commit/848bf90d8397c67ed9a21a179c54e0e067adcfec))
* route Windows surfaces through one workspace ([b20bf9f](https://github.com/ekho/verbemo/commit/b20bf9f63f39c6f98a837a123b18e0e904a118fe))
* share model downloads and resume the saved speaker request ([aa5c3d4](https://github.com/ekho/verbemo/commit/aa5c3d4690da42cac65a057614deff8fdc48fcd0))
* unify meeting library actions and recoverable deletion ([c51b84b](https://github.com/ekho/verbemo/commit/c51b84b73a3522c374749ea0572164d63da0fa03))
* unify Verbemo workspace around the approved UX ([2b05aa0](https://github.com/ekho/verbemo/commit/2b05aa0403abee3f891f8d03c79603ef1a3a7f0a))

### Bug Fixes

* align Windows meeting controls and shared download states ([ccc5a94](https://github.com/ekho/verbemo/commit/ccc5a94e4feca41205d6ddcb1a977eef70dfa5f6))
* close native interface review regressions ([6b711b2](https://github.com/ekho/verbemo/commit/6b711b26cd91d727d4c22a2524d49611b6b345ae))
* **windows:** await hook startup before cleanup and restore releases ([1988fd2](https://github.com/ekho/verbemo/commit/1988fd29db8147cca1599839a1611f1d427ff729)), closes [#19](https://github.com/ekho/verbemo/issues/19)
* **windows:** reject null transcript entries before summary generation ([0c0f756](https://github.com/ekho/verbemo/commit/0c0f756475a3f0dd5570c5125da6ba06cd4753e1))

## [0.2.3](https://github.com/ekho/verbemo/compare/verbemo-v0.2.2...verbemo-v0.2.3) (2026-10-20)

### Bug Fixes

* **windows:** fix hook cleanup and restore release builds ([82d6f58](https://github.com/ekho/verbemo/commit/82d6f58b7f8990101199ae5bf1bd8c8d4f3ae37c)), closes [#19](https://github.com/ekho/verbemo/issues/19)

## [0.2.2](https://github.com/ekho/verbemo/compare/verbemo-v0.2.1...verbemo-v0.2.2) (2026-10-20)

### Bug Fixes

* **ci:** temporarily pause Windows builds ([5c020b7](https://github.com/ekho/verbemo/commit/5c020b725f4f507aca76b482fc157f6b484cc6d6)), closes [#19](https://github.com/ekho/verbemo/issues/19) [#19](https://github.com/ekho/verbemo/issues/19)

## [0.2.1](https://github.com/ekho/verbemo/compare/verbemo-v0.2.0...verbemo-v0.2.1) (2026-10-20)

### Bug Fixes

* **release:** accept GitHub Actions repository metadata ([54c58d5](https://github.com/ekho/verbemo/commit/54c58d50841cd93995efa53287cddfb84ebc78f7))

## [0.2.0](https://github.com/ekho/verbemo/compare/1e8ed82d9a83cbd5686c145c4ca61d4f7ee9a701...verbemo-v0.2.0) (2026-10-20)

### Features

* **branding:** adopt the selected wave icon ([02fded1](https://github.com/ekho/verbemo/commit/02fded12e8d867a852c43f598bb2e6da8d83dbd2))
* **ci:** automate SemVer releases after merges ([8fd4ce9](https://github.com/ekho/verbemo/commit/8fd4ce9ffcf35287f00ee3571e311af5fbf270c4))
* **macos:** copy selected summaries and fix nested lists ([3d7e887](https://github.com/ekho/verbemo/commit/3d7e8874c25b572f33bad25a490fdc89ed564987))
* **macos:** copy summaries and preserve nested lists ([#13](https://github.com/ekho/verbemo/issues/13)) ([bdae823](https://github.com/ekho/verbemo/commit/bdae823301490d36c3301995323b6d4fa634c70b))
* **release:** publish unsigned previews without certificates ([6f7672b](https://github.com/ekho/verbemo/commit/6f7672b7e59d8934651c69da640f748620bc219f))

### Bug Fixes

* **macos:** allow idle sleep between meetings ([3a180f5](https://github.com/ekho/verbemo/commit/3a180f5956eeecf9206cb6ed3cfccffcc49844be))
* **macos:** allow idle sleep between meetings ([#12](https://github.com/ekho/verbemo/issues/12)) ([35ef682](https://github.com/ekho/verbemo/commit/35ef682d561a6bb227ff3366023419a011a802f3))
* **macos:** match calendar titles for early joins ([#15](https://github.com/ekho/verbemo/issues/15)) ([d3da787](https://github.com/ekho/verbemo/commit/d3da787fb5ef3dff4c8cb266fe29ca8ab9b91227)), closes [#14](https://github.com/ekho/verbemo/issues/14)
* **windows:** stop packaging nonexistent release notes ([4cd22f5](https://github.com/ekho/verbemo/commit/4cd22f51bd31b561379caabd3d518cf0d7a03f8a))

