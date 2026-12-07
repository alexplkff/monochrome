---
id: format
parent: lut
title: Совместимость файлов LUT с Core Image
type: research
status: closed
assignee: Codex
blocked_by: []
---

## Question

Какой минимальный поднабор `.cube` разумно поддержать для обмена с редакторами и как сохранить смысл его таблиц при загрузке в Core Image MonoCamera?

Сопоставить первичные источники по `.cube`, порядок RGB, входной диапазон, варианты 1D и 3D, цветовое пространство и требования `CIColorCube`. Указать границы заявляемой совместимости и контрольные данные для проверки импорта и обратного экспорта.

## Resolution

- Для первой версии подходит текстовый SDR `.cube` с одной `LUT_3D_SIZE`, входом и выходом в кодированном sRGB. Рекомендуемый диапазон размеров импорта — 2–65, размер экспорта по умолчанию — 33. При 65³ одна упакованная таблица занимает около 4,19 МиБ. Adobe задаёт `N³` троек RGB, где индекс входного R меняется быстрее G и B. Blackmagic документирует обмен 3D `.cube` размером 33³, а Adobe поддерживает `.cube` в Photoshop. [Спецификация Adobe, §§5–8](https://kono.phpage.fr/images/a/a1/Adobe-cube-lut-specification-1.0.pdf#page=7), [руководство DaVinci Resolve, с. 153](https://documents.blackmagicdesign.com/UserManuals/DaVinci_Resolve_21.1_Reference_Manual.pdf#page=153), [документация Photoshop](https://helpx.adobe.com/photoshop/desktop/save-and-export/export-files-to-different-formats/export-color-lookup-tables.html).
- Проверять размер файла и таблицы до выделения памяти, точное число строк и конечность чисел. Для первого выпуска принять входной диапазон 0…1, заданный явно или по умолчанию. Adobe описывает поканальные `DOMAIN_MIN` и `DOMAIN_MAX`, а парсер Resolve в OpenColorIO также распознаёт `LUT_3D_INPUT_RANGE`. Другой входной диапазон, одновременно заданные несовместимые диапазоны и 1D/shaper должны давать ясную ошибку. Adobe допускает выходные значения вне 0…1, поэтому ограничение SDR следует проверять явно при импорте, без скрытого обрезания таблицы. В файле нет стандартного поля для цветового пространства. Совместимость по синтаксису ничего не говорит о правильности применения LUT для Log или HDR к sRGB. Для экспорта диапазона 0…1 достаточно `LUT_3D_SIZE` и записей таблицы. [Спецификация Adobe, §§5–7](https://kono.phpage.fr/images/a/a1/Adobe-cube-lut-specification-1.0.pdf#page=7), [парсер Resolve .cube в OpenColorIO](https://github.com/AcademySoftwareFoundation/OpenColorIO/blob/main/src/OpenColorIO/fileformats/FileFormatResolveCube.cpp).
- Core Image принимает тот же порядок ячеек в виде `Float32` RGBA с предварительным умножением на альфу. Для непрозрачного фото достаточно дописать `1` к каждой тройке. Работающий сейчас `FilterEngine` явно задаёт sRGB. Для внешней таблицы `CIColorCubeWithColorSpace` позволяет явно указать её sRGB, сохранив действующий путь встроенной тоновой таблицы. [Документация `CIColorCubeWithColorSpace`](https://developer.apple.com/documentation/coreimage/cifilter-swift.class/colorcubewithcolorspace%28%29), [рабочее цветовое пространство Core Image](https://developer.apple.com/documentation/coreimage/cicontextoption/workingcolorspace).
- Проверка применения и экспорта должна включать нейтральную таблицу, перестановку каналов на насыщенных RGB и нелинейную таблицу на средних тонах и точках между узлами. Сравнивать обработанные RGB на одном исходнике до зерна и JPEG со значениями экспортированной таблицы в приложении и во внешнем редакторе, установив одинаковое цветовое пространство. Adobe рекомендует тетраэдрическую интерполяцию. Resolve по умолчанию использует трилинейную и даёт выбор тетраэдрической. Погрешность между узлами нужно измерить на целевом рендерере, прежде чем обещать совпадение. Локальный пробный рендер здесь численного подтверждения не дал. [Спецификация Adobe, §§7–8 и приложение A](https://kono.phpage.fr/images/a/a1/Adobe-cube-lut-specification-1.0.pdf#page=9), [руководство DaVinci Resolve, с. 152](https://documents.blackmagicdesign.com/UserManuals/DaVinci_Resolve_21.1_Reference_Manual.pdf#page=152).
