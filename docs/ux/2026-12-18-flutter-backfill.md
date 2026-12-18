# Studio · отправка существующих записей

[Патч T8](2026-12-18-flutter-backfill.patch) применяется внутри копии `flutter_studio`.
На 18 декабря 2026 года прототип лежал в основном checkout
`/Users/ekho/d/tools/verbemo/flutter_studio` как untracked. HEAD родительского
репозитория был `959feff4f901678dfe5abbc944960e4eaf259d99` и не содержит
эти исходники. Для воспроизведения нужна именно копия прототипа.

В инвентаризацию вошли 45 файлов из lib, test, tool/browser, assets, web
и оба файла pubspec. Исключены кэши, результаты сборки, отчёты, документация
и отдельные генераторы вне tool/browser. SHA-256 списка, полученного ниже,
должен совпасть перед применением патча. Новый каталог для работы создаётся
вне исходного checkout. Патч затрагивает десять файлов, в том числе
preferences.dart для сохранения скриптов и areas.dart для очереди.

```sh
set -eu
patch="$(pwd)/docs/ux/2026-12-18-flutter-backfill.patch"
work=$(mktemp -d)
rsync -a --exclude=.dart_tool --exclude=.ruff_cache --exclude=.flutter-plugins-dependencies \
  --exclude=build --exclude=__pycache__ /Users/ekho/d/tools/verbemo/flutter_studio/ "$work/"
cd "$work"
find lib test tool/browser assets web -type f ! -path '*/__pycache__/*' -print |
  LC_ALL=C sort | while read -r f; do shasum -a 256 "$f"; done >source.sha256
shasum -a 256 pubspec.yaml pubspec.lock >>source.sha256
echo 'cf508e92247e8946264f20f816d03ecb4adc4c72cd9743f9439de4832c3c661d  source.sha256' | shasum -a 256 -c -
git apply --check "$patch"
git apply "$patch"
export PATH=/private/tmp/verbemo-sdk-wh/bin:$PATH
flutter pub get --offline
flutter analyze --no-fatal-infos
flutter test
flutter build web
flutter build web --no-web-resources-cdn -t lib/widgetbook.dart
python3 -m http.server 8754 --bind 127.0.0.1 --directory build/web
```

Во втором терминале из того же каталога с Chrome и модулями Node
`playwright-core` и `pngjs` запустить
`WEBHOOKS=1 NARROW=1 WORKERS=6 node tool/browser/explore.cjs`.
Если порт 8754 занят, использовать свободный порт и заменить в локальной
копии explore.cjs адрес сервера на тот же порт. Проверка build-id.cjs
сравнивает SHA-256 полученного браузером и локального main.dart.js.

## Что проверять

В «Сценариях событий» создать скрипт или вебхук, подписанный на готовый
текст и итоги. В новой синтетической библиотеке 147 встреч дают 258 событий.
В тестовом примере с историей уже отправлены результаты 82 встреч,
у пяти нет подходящего результата. Остаются 60 встреч и 94 события.
В списке действий можно снова открыть выбор. В очереди доступны пауза,
отмена, симуляция нового события для первой ожидающей пары, фоновый
режим и детали попыток. Для проверки ошибок выбрать ответ сервера
в настройках или исход скрипта в журнале событий.

Каждое действие использует отдельный набор синтетических записей.
Перезапуск сохраняет объекты в памяти Studio. Перезагрузка браузера
сбрасывает состояние. При скорости 1 событие в секунду во время запуска скрипта доступна
кнопка «Демо · сбой во время запуска». После сбоя дождитесь окончания
остальных попыток или отмените оставшиеся. Неизвестный результат можно
повторить отдельно от ошибок. Ручной повтор сохраняет исходные данные,
идентификатор доставки и версию результата. Вариант «Отправить повторно»
в окне выбора создаёт новую доставку. Retry-After и удаление
синтетической записи проверяются на уровне модели.
Проверка не запускает скрипты, не отправляет вебхуки, не сохраняет секреты
и не подтверждает работу нативных приложений или системных уведомлений.

## Исходные SHA-256 изменяемых файлов

```text
95e7fa5affb47fc5f4168ec75e3c1a71e0ce24c37a1f8a535d7ceac0a4870b05  lib/areas.dart
4bfd7c7b04d077d975758b1103d3f289a345785acb6efb4abbdae9a6f8a663b1  lib/lab.dart
4680d34c02e08ecfcdd7afe1fe71c23eda631dea5bb8324ab8a92a9fa0ab6c35  lib/preferences.dart
ac490024d785f224529e243ab44e806ca1b88ed618994f82631abda92e107731  lib/services.dart
55e77d789da80e5ae7ce666b36ce75a30c78b1c089f909ac72370f9789b7e253  lib/webhook_ui.dart
a251a4e33d48625bcb9e451b03a6a765342b27294582cb2d72b763e5e7e968e0  lib/webhooks.dart
21395d826bf8d8176d7c5073fbd2a383021879884d1637330a2b16679a73bd4c  test/webhooks_test.dart
dff6b02c1f4e3607c1fa89223c91d3d636215d7de3aacedec581a793898eb43d  tool/browser/webhooks.cjs
```
