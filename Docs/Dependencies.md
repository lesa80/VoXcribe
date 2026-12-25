# Сторонние компоненты

| Компонент | Использование | Источник и файлы |
| --- | --- | --- |
| MarkdownUI 2.4.1 | Просмотр документов Markdown | [Локальные изменения](../Vendor/MarkdownUI/README.md), [MIT](../Vendor/MarkdownUI/LICENSE) |
| swift-cmark 0.9.0 | Разбор GitHub Flavored Markdown | [Исходный код](https://github.com/swiftlang/swift-cmark), COPYING включён в приложение |
| WhisperKit | Распознавание через Core ML | [argmax-oss-swift](https://github.com/argmaxinc/argmax-oss-swift), [версия SwiftPM](../Package.resolved). В пакет копируются LICENSE и NOTICES из checkout |
| Whisper | Large v3 и Large v3 Turbo | [Core ML](https://huggingface.co/argmaxinc/whisperkit-coreml), [токенизатор](https://huggingface.co/openai/whisper-large-v3), [Whisper-LICENSE](../Tools/Whisper-LICENSE) |
| GigaAM-v4 | Распознавание русской речи | [Исходная модель](https://huggingface.co/ai-sage/GigaAM-v4), [конвертация Core ML](https://huggingface.co/smkrv/gigaam-v4-e2e-rnnt-coreml) |
| Silero VAD | Обнаружение речи | [Core ML](https://huggingface.co/FluidInference/silero-vad-coreml), [Silero-LICENSE](../Tools/Silero-LICENSE), [FluidAudio-LICENSE](../Tools/FluidAudio-LICENSE) |
| Playwright Core и Chromium | Изолированный браузерный тест | [Инструкция для разработчика](Development.md#полный-прогон) |

Веса не входят в Git и ZIP приложения. В [каталоге](../Tools/models.json) указаны адреса файлов, ревизии, размеры и контрольные суммы. При изменении каталога проверьте источники, условия использования моделей и комплект уведомлений в [скрипте упаковки](../Tools/package.sh).

VoXcribe распространяется по [лицензии MIT](../LICENSE). Для сторонних компонентов и загружаемых моделей действуют условия их правообладателей.
