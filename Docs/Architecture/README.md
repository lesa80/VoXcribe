# Архитектура VoXcribe

[Руководство](../Guide.md) · [Сборка и тесты](../Development.md) · [Модель данных](DATA_MODEL.md) · [Формат расшифровки](TRANSCRIPT.md)

Приложение использует SwiftUI для интерфейса и AppKit для окна, меню и значка в строке состояния. [Entry.swift](../../Sources/VoXcribe/Entry.swift) запускает графическое приложение или дочерний процесс распознавания. Раскладка панелей определяется [размером окна](../../Sources/VoXcribe/WorkspaceLayout.swift).

## Путь записи

1. [Session](../../Sources/VoXcribe/Session.swift) координирует запись, паузы и остановку. [Recorder](../../Sources/VoXcribe/Recorder.swift) принимает микрофон и звук выхода Mac через Core Audio. Временные дорожки пишутся в PCM с частотой 48 кГц.
2. Для автозаписи по речи [SpeechGate](../../Sources/VoXcribe/SpeechGate.swift) использует Silero VAD и GigaAM. Проверка речи выполняется независимо от обновления индикаторов окна.
3. Для Jitsi Meet [расширение Chrome](../../Browser/README.md) передаёт звук через Native Messaging и [VoXcribeBridge](../../Browser/VoXcribeBridge.swift). [MeetingAudio](../../Sources/VoXcribe/MeetingAudio.swift) проверяет идентификаторы встречи и сессии, обрабатывает Int16 и собирает статистику. Имена поступают от клиента Jitsi. [JitsiJournal](../../Sources/VoXcribe/JitsiJournal.swift) хранит изменения комнаты и участников в течение записи. При остановке журнал сохраняется с временными дорожками до успешного экспорта пары M4A и JSON.
4. [Очередь экспорта](../../Sources/VoXcribe/AudioExportJob.swift) хранит ссылки на временные записи. [Writer](../../Sources/VoXcribe/Writer.swift) собирает M4A, проверяет число дорожек и длительность. При успешном сохранении можно автоматически запустить транскрибацию.

## Файлы и правки

[Индекс SQLite](../../Sources/VoXcribe/RecordingIndex.swift) хранит пути и метаданные. [Список записей](../../Sources/VoXcribe/Recordings.swift) связывает исходники с версиями текста. При удалении [RecordingTrash](../../Sources/VoXcribe/RecordingTrash.swift) проверяет идентичность файлов. Импорт сохраняет выбранные материалы в папке проекта. Оригинал остаётся на месте.

[Редактор](../../Sources/VoXcribe/TrackEditing.swift) хранит пики и интервалы правок. Для прослушивания и экспорта читает нужные части исходника. Результат монтажа сохраняется отдельно.

## Сборка видео

[MovieProject](../../Sources/VoXcribe/MovieProject.swift) группирует фрагменты из `videoClips` по источнику и идентификатору участника. Он размещает их на шкале исходного M4A по `audioSeconds`. На границах интервалов пересчитывается состав видимых потоков. Смежные интервалы с одинаковым набором кадров объединяются.

[MovieComposition](../../Sources/VoXcribe/MovieComposition.swift) строит одну композицию для AVPlayer и [экспорта MP4](../../Sources/VoXcribe/MovieExport.swift). [MovieJob](../../Sources/VoXcribe/MovieEditor.swift) принадлежит библиотеке и удерживает выбранную композицию до окончания записи файла. Смена вкладки или параметров предпросмотра не меняет уже запущенное задание.

## Распознавание

[Transcription](../../Sources/VoXcribe/Transcription.swift) хранит состояние задания и очередь автоматической обработки. [Recognition](../../Sources/VoXcribe/Recognition.swift) запускает дочерний процесс с флагом `--asr-server`. [Worker](../../Sources/VoXcribe/Worker.swift) принимает по одному запросу в строке JSON, читает блоки аудио, возвращает прогресс, реплики и признак завершения. При повторном запросе с той же моделью можно использовать уже загруженный экземпляр. Через минуту простоя он выгружается.

Для русского языка используется [GigaAM-v4 E2E](../../Sources/VoXcribe/GigaAM.swift) на Core ML. [TinyASR](../../Sources/VoXcribe/TinyASR.swift) распознаёт русскую, украинскую и английскую речь на CPU и использует собственный детектор речи. При включённом отборе речи временные метки возвращаются на шкалу исходника. [TranscriptDocument](../../Sources/VoXcribe/TranscriptDocument.swift) сопоставляет разметку с правками для чата и редактора.

## Локальное хранение

В `~/Library/Application Support/VoXcribe/` находятся каталог моделей `Models/`, временные записи `Recordings/`, файлы интеграции `Connect/` и индекс записей. Удаление временных записей может сделать восстановление невозможным. Папку для проектов выбирает пользователь. В каждом проекте медиафайлы хранятся в `Media/`, версии текста и их разметка в `Transcripts/`, параметры видеомонтажа в `Edit/`.
