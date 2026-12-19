# Реализация после 0.35.0

[Обновление покрытия после 0.36.0](coverage.md)

[План](plan.md) · [Исходная матрица](README.md) · [Справочник и параметры](../../mcp-workspace.md)

Ветка добавляет 35 общих инструментов и 14 дополнительных на macOS. Вместе с 21 прежним инструментом это 56 на Windows и 70 на macOS. Перечень в запущенной версии доступен через tools/list. Разрешения общие для клиентов с токеном одного экземпляра приложения. Права на запись выдаются в UI. У обработчиков остался свой сохраняемый переключатель.

| Строки | Действия через MCP | Граница |
|---|---|---|
| 01–02 | get_app_status, request_local_action, open_app_view | Мастер, проба звука и системные диалоги требуют участия пользователя |
| 03–05 | get_recording_status, start_recording, change_recording, read_live_transcript, на Mac также start_calendar_recording | Состояние и уровни снимаются на момент запроса. Для live используется смещение, замены предварительного текста возможны |
| 06 | preview_import, start_import, get_import, cancel_import | Файлы выбираются локально. Возвращаются счётчики результата |
| 07–09 | list_meetings, search_meetings, get_meeting, view, list_jobs, get_job, на Mac также list_processing_operations и cancel_job | Стадии не дают полного журнала запусков и всех причин предупреждений UI |
| 10–12 | rename_meeting, preview_deletion, delete_meetings, undo_deletion, на Mac preview_merge и merge_recordings | Удаление подтверждается по одной встрече. Для объединения можно передать несколько |
| 13–15 | Чтение версий, расшифровок, сводок и аудио, open_app_view, control_playback, request_local_action | Перемотка по времени. Системный буфер обмена остаётся у клиента |
| 16–19 | preview_processing, start_processing, set_summary_instruction, download_model | Одноразовый движок для повторной расшифровки. Повтор и пропуск разделения голосов на Mac |
| 20–22 | assign_speaker, get_meeting, на Mac list_calendars, suggest_user_emails, search_calendar_events, set_meeting_event | Изменение текущей версии. Для событий нужен доступ ОС |
| 23–27 | get_settings, describe_settings, validate_settings, update_settings, check_provider, set_provider_secret | Доступные ключи определяет схема. Пути, внешние адреса и выдача прав остаются в UI |
| 28–29 | list_models, download_model, cancel_model_download, delete_model, на Mac настройки очистки, preview_cleanup, apply_cleanup и get_cleanup_report | Локальная политика и немедленный запуск разделены. Подробный отчёт с путями остаётся на Mac |
| 30–35 | Инструменты обработчиков и доставок из 0.35.0, test_webhook_draft, расширенные результаты архива | Поиск фильтрует видимый список. Изменение набора отправки требует явных исключений |
| 36 | get_ktalk_status, request_ktalk_setup, get_settings на Mac | Запуск и перезапуск требуют локального подтверждения |
| 37–39 | get_capabilities, open_app_view, get_app_info, check_for_updates, request_local_action | Копирование и ротация токена, выдача доступа, автозапуск и установка остаются локальными. Выход требует подтверждения на компьютере |

## Проверки и ограничения

- Tests/scripts/test_mcp_workspace.py сравнивает права, параметры новых инструментов и таблицу справочника. Новые кнопки UI и ключи схемы сами по себе тестом не обнаруживаются.
- На Mac сценарий workspaceSwitchesAndRoundTrip использует отдельный профиль, AppKit и HTTP. На Windows тот же основной сценарий проверяется через окно, переключатели и stdio. Проверки отдельных действий не доказывают прохождение всех 39 сценариев на реальном звуке и внешних службах.
- Одноразовые подтверждения защищают от повтора ряда операций. Общего журнала идемпотентности и восстановления результатов после перезапуска нет. При потере ответа нужно перечитать состояние.
