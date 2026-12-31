# Модель данных VoXcribe

[Архитектура](README.md) · [Формат расшифровки](TRANSCRIPT.md)

Каждый проект имеет постоянный UUID. [Манифест](../../Sources/VoXcribe/ProjectFolder.swift) `project.json` хранит название, относительные пути к медиафайлам, дорожки, версии текста и параметры проекта. Импорт помещает в проект независимую копию выбранных материалов.

## Как связаны данные

На схеме показана одна запись библиотеки. Линии обозначают связи, которые устанавливает приложение. Кратность указана со стороны зависимого объекта. Пунктиром показаны ссылки по пути, индексу или имени файла.

```mermaid
flowchart TD
    SQL["SQLite · projects.id и path"] -.-> Manifest["project.json · UUID"]
    SQL -->|"info · 0..1"| Cache["Метаданные в BLOB"]
    Manifest -->|"primary"| Clip["Запись · Clip.id"] -->|"0..1 доступный файл"| Media["Аудио · Media"]
    Media -->|"1..N"| Track["Дорожка · Track"]
    Manifest --> Links["versions"]
    Links -.->|"0..N версий"| TXT["Текущий текст · TXT"]
    TXT -.->|"0..1 парный JSON"| Archive["TranscriptArchive"]
    Archive -->|"0..N"| Revision["Замена · Revision"]
    Archive -->|"0..N"| Chunk["Сегмент · Chunk"]
    Chunk -->|"0..N"| Word["Слово · Word"]
    Chunk -.->|"track · 0..1"| Track
    Manifest -.->|"media · 0..1 на встречу"| Journal["Журнал · .jitsi.json"]
    Journal -->|"0..N"| Event["Изменение комнаты · Event"]
    Journal -->|"0..N"| Video["Описание фрагмента · VideoClip"]
    Video -.->|"suffix · 0..1 файл"| MP4["Фрагмент · .jitsi.mp4"]
```

Число `0` допускает отсутствие данных. Например, запись может быть видна в списке после переноса аудиофайла. У открытого `Media` всегда есть хотя бы одна аудиодорожка. Путь в списке связанных файлов сам по себе не гарантирует, что файл ещё существует.

## Что хранится на диске

| Хранилище | Содержимое | Как найти |
| --- | --- | --- |
| Каталог SQLite | UUID, пути, закладки и кэш метаданных | `~/Library/Application Support/VoXcribe/<bundleID>-projects.sqlite` |
| Папка проектов | Отдельная папка для каждой записи | По умолчанию `~/Music/VoXcribe`, выбор папки хранится в `recordingFolderPath` |
| UserDefaults | Связи файлов, очереди и предпочтения | Ключи перечислены ниже |
| Папка восстановления | Временные дорожки и файлы незавершённого экспорта | `~/Library/Application Support/VoXcribe/Recordings/<UUID>/` |
| Локальные модели | Загруженные файлы распознавания и детекции речи | `~/Library/Application Support/VoXcribe/Models/` |

Пути определены в [Recordings](../../Sources/VoXcribe/Recordings.swift), [RecordingFolder](../../Sources/VoXcribe/RecordingFolder.swift), [Recorder](../../Sources/VoXcribe/Recorder.swift) и [ModelPaths](../../Sources/VoXcribe/ModelPaths.swift).

### Индекс библиотеки

[RecordingIndex](../../Sources/VoXcribe/RecordingIndex.swift) создаёт две таблицы.

```sql
CREATE TABLE IF NOT EXISTS recordings(path TEXT PRIMARY KEY, info BLOB);
CREATE TABLE IF NOT EXISTS projects(id TEXT PRIMARY KEY, path TEXT UNIQUE, bookmark BLOB);
```

- `projects.id` хранит UUID проекта. Закладка помогает найти перемещённую папку. `path` указывает на основной медиафайл, его URL используется как `Clip.id` в текущем сеансе.
- `info` — необязательный JSON в BLOB. При добавлении записи индекс получает только путь. После проверки файла приложение заполняет `size` (байты), `modified` (дата изменения), `date` (дата создания или изменения), `seconds` (длительность) и `source` (подпись источника). Кэш используется повторно при совпадении размера и даты изменения.
- `Clip.missing` и `Clip.done` вычисляются при проверке аудио и поиске TXT. Эти признаки в таблицу не записываются.

### Пример папки проекта

```text
Совещание/
  project.json
  Media/
    Совещание.m4a
    Совещание.jitsi.json
    Совещание · 001 Вся вкладка конференции.jitsi.mp4
  Transcripts/
    <UUID>.txt
    <UUID>.transcript.json
  Edit/
    video.json
  Exports/
```

`versions` содержит идентификаторы версий, пути к текстам и ссылки на родительские версии. `current` и `pinned` хранят выбор версии. У старых записей до переноса связь с файлами задаёт `transcriptHistory`.

### Аудио, текст и правки

| Объект | Поля и смысл |
| --- | --- |
| [Media и Track](../../Sources/VoXcribe/Media.swift) | У файла есть URL, длительность и дорожки. `Track.id` — индекс от нуля в пределах файла. `label` — подпись, которая может повторяться. |
| [TranscriptArchive](../../Sources/VoXcribe/TranscriptDocument.swift) | В `.transcript.json` с тем же базовым именем, что и TXT, хранятся `version`, `engine`, `duration`, `original`, `segments` и необязательный массив `history`. |
| [Chunk и Word](../../Sources/VoXcribe/Transcript.swift) | Сегмент содержит `time`, `label`, `text` и при наличии `end`, `track`, `words`. Слово имеет `time`, `end`, `text`. Время отсчитывается в секундах от начала аудио. |
| [Revision](../../Sources/VoXcribe/TranscriptDocument.swift) | Одна замена при сохранении. Поля `start` и `removed` измеряются в единицах UTF-16 относительно предыдущего текста. `inserted` содержит вставку, `savedAt` — время сохранения. |

Актуальный текст читается из TXT. Чат и текстовый редактор работают с одной расшифровкой. При сохранении новой версии исходный текст распознавания остаётся в `original`, а замены последовательно добавляются в `history`. Если парный JSON отсутствует или не проходит проверку, за основу берётся содержимое TXT без исходной разметки.

**При передаче файлов учитывайте, что JSON может содержать текст, удалённый из последней версии TXT.**

### Jitsi и видеомонтаж

[Журнал встречи](../../Sources/VoXcribe/JitsiJournal.swift) получает имя аудио с расширением `.jitsi.json`. Он хранит идентификатор сессии, сведения о сайте и версии расширения, время начала и завершения, параметры записи, события, соответствия участников дорожкам и описания видео.

- `events[]` записывает изменения. В `state` попадает изменившееся состояние комнаты, в `participants` — новые и изменившиеся участники, в `departed` — идентификаторы вышедших. Для восстановления состава события нужно применить по порядку.
- `participantTracks` связывает идентификатор участника с **подписью** аудиодорожки. Числовой индекс дорожки используется отдельно в `Chunk.track`.
- [VideoClip](../../Sources/VoXcribe/VideoSource.swift) содержит `source` (вкладка, демонстрация, выступающий, камеры участников или своя камера), необязательный `participant`, размеры кадра, `suffix` и `audioSeconds`. [Writer](../../Sources/VoXcribe/Writer.swift) соединяет основу имени аудио, разделитель ` · ` и суффикс.
- [MovieProject](../../Sources/VoXcribe/MovieProject.swift) читает длительность из MP4 и размещает его на шкале M4A по `audioSeconds`. Например, фрагмент длительностью 12 секунд со смещением 7,5 секунды занимает интервал от 7,5 до 19,5 секунды, если аудио достаточно длинное. Для сборки нужны исходное аудио, журнал и доступные фрагменты.

## Очереди, настройки и состояние сеанса

| Ключ UserDefaults | Что переживает перезапуск |
| --- | --- |
| `projectIndexReady`, `projectsFallback` | Состояние индекса проектов и резервные пути при недоступности SQLite. Старые `recordings` и `catalogMigrated` нужны при переходе. |
| `transcriptHistory`, `migratedProjects` | Связи файлов старых записей и данные для возврата к исходным файлам после переноса. |
| [pendingExports](../../Sources/VoXcribe/AudioExportJob.swift) | Массив заданий с идентификатором папки восстановления и назначением экспорта. В папке находятся PCM, для встречи также возможны `meeting.json`, `room.json` и видео. |
| [recognitionQueue](../../Sources/VoXcribe/Transcription.swift) | Очередь распознавания хранит путь, UUID проекта при наличии, модель, язык и параметры обработки речи. |
| [connectOptions, ignoreJitsi](../../Sources/VoXcribe/Conference.swift) и [jitsiVideo](../../Sources/VoXcribe/MeetingVideo.swift) | Настройки интеграции и автозаписи, игнорирование Jitsi, набор видеоисточников, качество и частота кадров. |

[MovieEditor](../../Sources/VoXcribe/MovieEditor.swift) сохраняет параметры видеомонтажа проекта в `Edit/video.json`. Черновики аудиомонтажа остаются в памяти до завершения сеанса. Файлы экспорта сохраняются отдельно.

## Что происходит при удалении

«Убрать из списка» удаляет запись из каталога. Файлы остаются на диске. Перед переносом папки проекта в Корзину [Recordings](../../Sources/VoXcribe/Recordings.swift) проверяет её состав, вложенные проекты и связи с другими записями. Для дополнительных файлов требуется отдельное подтверждение. У старых записей [RecordingTrash](../../Sources/VoXcribe/RecordingTrash.swift) проверяет идентичность отдельных файлов и защищает файлы, используемые другими записями.
