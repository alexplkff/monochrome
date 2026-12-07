---
title: Поддержка LUT в MonoCamera
labels: [wayfinder:map]
---

## Destination

Согласовать, как MonoCamera импортирует, применяет и экспортирует LUT, сохраняя согласованность живого предпросмотра и итогового снимка.

## Notes

- Карта ведётся локально. Для обсуждения решений используются Wayfinder, grilling и domain-modeling. Термины действующей камеры описаны в [глоссарии](../../GLOSSARY.md).
- База анализа — `main` на `e002b11` с текущими локальными изменениями. Коммит добавил жребий и спуск кнопкой громкости. Жребий получает копию параметров профиля и меняет в ней контраст и зерно. См. [CameraDraw](../../MonoCamera/Filters/CameraDraw.swift) и [CameraViewModel](../../MonoCamera/App/CameraViewModel.swift).
- [FilterEngine](../../MonoCamera/Filters/FilterEngine.swift) использует sRGB и строит внутреннюю 32³ таблицу для RGB-уровней, чёрно-белого смешивания и мастер-уровней, когда уровни отличаются от нейтральных. Контраст и зерно идут отдельными шагами.
- [Видоискатель](../../MonoCamera/Rendering/MetalPreviewRenderer.swift) и JPEG используют общий фильтр. При двойной экспозиции оба пути передают в него уже смешанный кадр. [Цветной оригинал](../../MonoCamera/Storage/PhotoLibraryService.swift) сохраняется отдельно. [Очередь снимков](../../MonoCamera/Storage/PhotoProcessingQueue.swift) получает параметры на момент спуска, а [хранилище двойной экспозиции](../../MonoCamera/Storage/DoubleExposureStore.swift) сохраняет параметры второго спуска для повторной записи композиции.
- [Редактор профиля](../../MonoCamera/Views/ProfileEditorView.swift) уже поддерживает черновик, Live View и Save/Cancel. [Репозиторий профилей](../../MonoCamera/Presets/PresetRepository.swift) хранит настройки в `presets.json` с миграцией старой версии.
- Для выбора и сохранения файлов на iPhone подходят системные диалоги SwiftUI. После выбора таблицу можно проверить и сохранить собственную копию, чтобы профиль продолжал работать после перемещения файла. См. [SwiftUI fileImporter и fileExporter](https://developer.apple.com/documentation/swiftui/view-presentation).
- [Гистограмма](../../MonoCamera/Camera/CameraController.swift#L512) строится из входного буфера камеры, а Live View показывает результат фильтра.

## Decisions so far

- [Совместимость файлов LUT с Core Image](tickets/format.md) — исследован общий поднабор 3D `.cube` для SDR и условия совместимости с текущим sRGB-конвейером. Проверка точности на iPhone потребуется при реализации.
- [Роль импортированного LUT в обработке кадра](tickets/role.md) — LUT перед чёрно-белым тоном, нейтральные значения для новой таблицы.
- [Принадлежность LUT и срок его хранения](tickets/lifetime.md) — профиль помнит ручной вариант и правки каждой таблицы.
- [Содержимое экспортируемого LUT](tickets/export.md) — экспорт текущего тона в `.cube` 33³.

## Not yet specified

- Управление списком ранее импортированных таблиц и проверка точности экспорта между узлами сетки во внешнем редакторе.

## Out of scope

- RAW/DNG и изменения алгоритма зерна.
