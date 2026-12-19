# Покрытие после 0.36.0

[Исходные 39 групп](README.md) · [Инструменты 0.36.0](implementation.md) · [Параметры вызовов](../../mcp-workspace.md)

Обновление добавляет семь инструментов на каждой платформе. Всего на macOS 77, на Windows 63. Здесь учтены как самостоятельные команды, так и запросы, которые пользователь завершает в приложении.

| Группы | Дополнения и способ проверки |
|---|---|
| 01–02, 37–39 | В get_capabilities есть сборка и доступы. Через request_local_action можно запросить завершение мастера с локальным подтверждением, проверку звука и доступ к микрофону. На Windows проверка звука открывает системные параметры. Установку обновлений, выдачу прав, копирование и смену токена выполняет только пользователь. |
| 03–05 | open_app_view поддерживает live. При чтении предварительного текста передавайте cursor. При gap замените локальную копию с начала. Состояние микрофона не гарантирует качество звука. |
| 06 | get_import показывает результаты по выбранным файлам. Выбор выполняется в системном диалоге. |
| 07–09, 16–19 | list_library_view возвращает идентификаторы по штатным фильтрам. list_job_history и get_job_history показывают вызовы и наблюдавшуюся обработку. Для текущей стадии есть list_jobs. Не все текстовые предупреждения UI имеют отдельный машинный код. |
| 10–12 | preview_batch_deletion принимает до 100 встреч. После проверки состава подтвердите delete_meetings. Для undo_deletion используйте идентификатор группы или конкретного удаления. Проверьте результат по каждой встрече. |
| 13–15, 20–22 | get_playback и control_playback с play_from работают с открытой встречей. request_meeting_action запрашивает открытие папки или копирование расшифровки и сводки в текстовом формате или Markdown. На Mac можно открыть сохранённый transcript.md. Выбор версии и участников доступен через инструменты библиотеки. |
| 23–27, 36 | Таблица ниже показывает способ изменения каждого параметра. Для календарей на Mac дополнительно требуется доступ calendar. Для совместимого с OpenAI сервиса предусмотрено отдельное место хранения ключа. |
| 28–29 | list_models показывает размер, свободное место и состояние загрузки. На Mac открыть локальный отчёт об очистке можно через request_local_action с cleanup_report и правом deletion. |
| 30–35 | У обработчиков и доставок сохранены свои права и подтверждения. Повторяемые команды поддерживают ключ запроса. Для архивной отправки по-прежнему нужны предпросмотр и явное подтверждение. |

## Поля настроек

Прочерк означает отсутствие поля в SettingsSchema этой платформы. request_setting_edit открывает соответствующую страницу. Для recordings_dir он вызывает выбор папки. Приложение не принимает произвольный путь, адрес сервиса или разрешение через этот вызов. Условные поля зависят от выбранного движка. set_provider_secret записывает ключ в управляемое приложением хранилище, не меняет произвольный файл и не возвращает значение. На Windows ключи провайдеров хранятся отдельно от схемы.

Tests/scripts/test_mcp_workspace.py сверяет эту таблицу с обеими схемами и списками допустимых изменений, проверяет перечень страниц и контракты инструментов. Проверка не распознаёт новые кнопки на существующих страницах. Для таких изменений при ревью нужно проверить действие, права и тесты на обеих системах.

| Параметр | macOS | Windows |
|---|---|---|
| `auto_record.any_app` | update_settings | — |
| `auto_record.apps` | update_settings | update_settings |
| `auto_record.calendar` | update_settings | — |
| `auto_record.enabled` | update_settings | update_settings |
| `auto_record.ignore_apps` | update_settings | update_settings |
| `auto_record.max_duration_minutes` | update_settings | update_settings |
| `auto_record.mic_activity` | update_settings | update_settings |
| `auto_record.min_duration_seconds` | update_settings | update_settings |
| `auto_record.silence_stop_minutes` | update_settings | update_settings |
| `auto_record.start_delay_seconds` | update_settings | update_settings |
| `auto_record.stop_delay_seconds` | update_settings | update_settings |
| `calendar` | update_settings | — |
| `calendar_ids` | update_settings | — |
| `call_integrations.ktalk.accessibility` | request_setting_edit | — |
| `call_integrations.ktalk.enabled` | request_setting_edit | — |
| `call_integrations.ktalk.launch_on_start` | request_setting_edit | — |
| `call_integrations.ktalk.space_url` | request_setting_edit | — |
| `cleanup.days` | update_settings | — |
| `cleanup.mode` | update_settings | — |
| `dock_icon` | update_settings | — |
| `event_action_timeout_seconds` | update_event_settings | update_event_settings |
| `event_actions` | create_event_action / update_event_action / delete_event_action | create_event_action / update_event_action / delete_event_action |
| `interface_language` | update_settings | update_settings |
| `interface_theme` | update_settings | update_settings |
| `keep_audio` | update_settings | update_settings |
| `live_transcription.enabled` | update_settings | update_settings |
| `mcp.allow_event_changes` | request_setting_edit | request_setting_edit |
| `mcp.enabled` | request_setting_edit | request_setting_edit |
| `mcp.port` | request_setting_edit | request_setting_edit |
| `menu_bar_icon` | update_settings | — |
| `mic_voice_processing` | update_settings | — |
| `offline_echo_cancellation` | update_settings | — |
| `recordings_dir` | request_setting_edit | request_setting_edit |
| `speaker_names.backend` | update_settings | update_settings |
| `speaker_names.enabled` | update_settings | update_settings |
| `speaker_names.model` | update_settings | update_settings |
| `start_at_login` | — | request_setting_edit |
| `summary.api_key_path` | set_provider_secret / request_setting_edit | — |
| `summary.backend` | update_settings | update_settings |
| `summary.enabled` | update_settings | update_settings |
| `summary.language` | update_settings | update_settings |
| `summary.model` | update_settings | update_settings |
| `summary.ollama_base_url` | request_setting_edit | request_setting_edit |
| `summary.ollama_model` | update_settings | update_settings |
| `summary.openai_api_key_path` | set_provider_secret / request_setting_edit | — |
| `summary.openai_base_url` | request_setting_edit | request_setting_edit |
| `summary.openai_compatible` | request_setting_edit | request_setting_edit |
| `summary.openai_compatible_api_key_path` | set_provider_secret / request_setting_edit | — |
| `summary.openai_model` | update_settings | update_settings |
| `summary.template` | update_settings | update_settings |
| `system_audio` | update_settings | update_settings |
| `taskbar_icon` | — | update_settings |
| `transcript_echo_filter` | update_settings | update_settings |
| `transcription.assemblyai.api_key_path` | set_provider_secret / request_setting_edit | — |
| `transcription.assemblyai.speech_model` | update_settings | update_settings |
| `transcription.cloud` | update_settings | update_settings |
| `transcription.diarization_model` | update_settings | — |
| `transcription.diarization_threshold` | update_settings | — |
| `transcription.elevenlabs.api_key_path` | set_provider_secret / request_setting_edit | — |
| `transcription.enabled` | update_settings | update_settings |
| `transcription.engine` | update_settings | update_settings |
| `transcription.language` | update_settings | update_settings |
| `transcription.local_diarization` | update_settings | — |
| `transcription.local_engine` | update_settings | update_settings |
| `transcription.model` | update_settings | — |
| `transcription.openai.api_key_path` | set_provider_secret / request_setting_edit | — |
| `transcription.openai.model` | update_settings | update_settings |
| `tray_icon` | — | update_settings |
| `user_email` | update_settings | update_settings |
| `user_name` | update_settings | update_settings |
| `window` | update_settings | — |
