# Настройки Verbemo 0.35.0 по ключам

[Аудит](README.md) · [План](plan.md)

Сопоставлены уникальные декларации обоих SettingsSchema и фактические ответы get_settings без фильтра. Условные строки схемы включены независимо от текущего движка. Это инвентаризация контракта, видимость поля в конкретной конфигурации может отличаться. Отдельные элементы мастера и системные переключатели разобраны в аудите.

| Платформа | В схеме | В ответе | Обычные поля | Только признак | Через list_event_actions вместо get_settings | Без чтения |
|---|---:|---:|---:|---:|---:|---:|
| macOS | 68 | 62 | 53 | 9 | 3 | 6 |
| Windows | 46 | 50 | 43 | 7 | 3 | 0 |

«Чтение» означает наличие поля, без гарантии непустого значения. «Флаг» означает redacted и сведения о наличии, включая пути к ключам. ¹ отмечает дополнительную проекцию вне SettingsSchema. Прочерк означает отсутствие в обоих проверенных списках этой платформы. Настройки с разными именами, например api_key_path и api_key, показаны отдельно.

Для записи в 0.35.0 доступны только операции с обработчиками и их доставками. event_actions меняется по одному объекту, event_action_timeout_seconds через update_event_settings. Разрешение mcp.allow_event_changes доступно только для чтения через list_event_actions. Срок истории retention_days имеет отдельный контракт list_event_actions / update_event_settings. Его нельзя смешивать с очисткой встреч cleanup. Изменение остальных параметров предусмотрено в этапах B, F и G плана с отдельными ограничениями для секретов и самого MCP.

| Ключ | macOS | Windows |
|---|---|---|
| `auto_record.any_app` | чтение | — |
| `auto_record.apps` | чтение | чтение |
| `auto_record.calendar` | чтение | — |
| `auto_record.enabled` | чтение | чтение |
| `auto_record.ignore_apps` | чтение | чтение |
| `auto_record.max_duration_minutes` | чтение | чтение |
| `auto_record.mic_activity` | чтение | чтение |
| `auto_record.min_duration_seconds` | чтение | чтение |
| `auto_record.silence_stop_minutes` | чтение | чтение |
| `auto_record.start_delay_seconds` | чтение | чтение |
| `auto_record.stop_delay_seconds` | чтение | чтение |
| `calendar` | чтение | — |
| `calendar_ids` | чтение | — |
| `call_integrations.ktalk.accessibility` | пробел | — |
| `call_integrations.ktalk.enabled` | пробел | — |
| `call_integrations.ktalk.launch_on_start` | пробел | — |
| `call_integrations.ktalk.space_url` | пробел | — |
| `cleanup.days` | пробел | — |
| `cleanup.mode` | пробел | — |
| `dock_icon` | чтение | — |
| `event_action_timeout_seconds` | обработчики | обработчики |
| `event_actions` | обработчики | обработчики |
| `interface_language` | чтение | чтение |
| `interface_theme` | чтение | чтение |
| `keep_audio` | чтение | чтение |
| `live_transcription.enabled` | чтение | чтение |
| `mcp.allow_event_changes` | обработчики | обработчики |
| `mcp.enabled` | чтение | чтение |
| `mcp.port` | чтение | чтение |
| `mcp.token` | флаг¹ | флаг¹ |
| `menu_bar_icon` | чтение | — |
| `mic_voice_processing` | чтение | — |
| `offline_echo_cancellation` | чтение | — |
| `recordings_dir` | чтение | чтение |
| `speaker_names.backend` | чтение | чтение |
| `speaker_names.enabled` | чтение | чтение |
| `speaker_names.model` | чтение | чтение |
| `start_at_login` | — | чтение |
| `summary.api_key` | — | флаг¹ |
| `summary.api_key_path` | флаг | — |
| `summary.backend` | чтение | чтение |
| `summary.enabled` | чтение | чтение |
| `summary.language` | чтение | чтение |
| `summary.model` | чтение | чтение |
| `summary.ollama_base_url` | чтение | чтение |
| `summary.ollama_model` | чтение | чтение |
| `summary.openai_api_key` | — | флаг¹ |
| `summary.openai_api_key_path` | флаг | — |
| `summary.openai_base_url` | чтение | чтение |
| `summary.openai_compatible` | чтение | чтение |
| `summary.openai_compatible_api_key` | — | флаг¹ |
| `summary.openai_compatible_api_key_path` | флаг | — |
| `summary.openai_model` | чтение | чтение |
| `summary.template` | чтение | чтение |
| `system_audio` | чтение | чтение |
| `taskbar_icon` | — | чтение |
| `transcript_echo_filter` | чтение | чтение |
| `transcription.assemblyai.api_key` | флаг¹ | флаг¹ |
| `transcription.assemblyai.api_key_path` | флаг | — |
| `transcription.assemblyai.speech_model` | чтение | чтение |
| `transcription.cloud` | чтение | чтение |
| `transcription.diarization_model` | чтение | — |
| `transcription.diarization_threshold` | чтение | — |
| `transcription.elevenlabs.api_key` | флаг¹ | флаг¹ |
| `transcription.elevenlabs.api_key_path` | флаг | — |
| `transcription.enabled` | чтение | чтение |
| `transcription.engine` | чтение | чтение |
| `transcription.language` | чтение | чтение |
| `transcription.local_diarization` | чтение | — |
| `transcription.local_engine` | чтение | чтение |
| `transcription.model` | чтение | — |
| `transcription.openai.api_key` | — | флаг¹ |
| `transcription.openai.api_key_path` | флаг | — |
| `transcription.openai.model` | чтение | чтение |
| `tray_icon` | — | чтение |
| `user_email` | чтение | чтение |
| `user_name` | чтение | чтение |
| `window` | чтение | — |
