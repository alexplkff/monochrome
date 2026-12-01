import SwiftUI

// Размеры указаны в пунктах. Здесь находятся параметры оформления камеры и редакторов.
enum CameraUIStyle {
    enum Palette {
        /// Фон главного экрана и полей вокруг фотографии.
        static let background = Color.black
        /// Основной цвет надписей, иконок и регуляторов.
        static let foreground = Color.white
        /// Цвет статуса сохранения и вспомогательных подсказок в редакторе наложения.
        static let secondary = Color.white.opacity(0.7)
        /// Цвет подписей к шкалам и пояснения о предпросмотре зерна.
        static let muted = Color.white.opacity(0.6)
        /// Цвет номера кадра при двойной экспозиции.
        static let frameCounter = Color.white.opacity(0.65)
        /// Цвет предупреждений о несохранённых кадрах.
        static let warning = Color.orange
        /// Фон панели редактирования профиля и панели двойной экспозиции.
        static let panel = Color(white: 0.12)
        /// Полупрозрачный фон меню профилей и регулятора EV.
        static let controlBackground = Color.black.opacity(0.65)
        /// Фон подписи фиксации фокуса и экспозиции.
        static let focusBackground = Color.black.opacity(0.7)
        /// Цвет рамки фокуса и подписи AE/AF LOCK.
        static let focus = Color.yellow
        /// Цвет значка принудительной вспышки на панели камеры.
        static let flash = Color.yellow
        /// Фон графика уровней.
        static let graphBackground = Color(white: 0.16)
        /// Цвет линий сетки графика.
        static let graphGrid = Color.white.opacity(0.12)
        /// Цвет диагонали нейтральной кривой и дорожки маркеров.
        static let graphGuide = Color.white.opacity(0.35)
        /// Цвет рамки графика.
        static let graphBorder = Color.white.opacity(0.5)
        /// Прозрачность заливки гистограммы и активного индикатора канала.
        static let channelFillOpacity = 0.25

        /// Цвет кривой, гистограммы и кнопки выбранного канала.
        static func channel(_ channel: LevelChannel) -> Color {
            switch channel {
            case .master: .white
            case .red: .red
            case .green: .green
            case .blue: .blue
            }
        }
    }

    enum Typography {
        /// Шрифт счётчика сохранения и строки «Очередь заполнена».
        static let queue = Font.system(size: 11, design: .monospaced)
        /// Шрифт коротких подсказок и счётчика повторов.
        static let caption = Font.system(size: 11)
        /// Шрифт меню режима съёмки и номера кадра.
        static let captureMode = Font.system(size: 12, weight: .medium)
        /// Шрифт подписи импортирования и предупреждений в панели наложения.
        static let warning = Font.system(size: 12)
        /// Шрифт заголовков редакторов и секций.
        static let section = Font.system(size: 12, weight: .semibold, design: .monospaced)
        /// Шрифт подсказок панели и переключателя предпросмотра зерна.
        static let body = Font.system(size: 13)
        /// Шрифт подписи «EV» и числового значения экспокоррекции.
        static let exposure = Font.system(size: 12, weight: .medium, design: .monospaced)
        /// Шрифт текущего профиля в нижней полосе.
        static let profile = Font.system(size: 15, weight: .semibold, design: .monospaced)
        /// Шрифт значения увеличения объектива.
        static let lens = Font.system(size: 17, weight: .semibold, design: .monospaced)
        /// Шрифт стрелки меню режима.
        static let modeChevron = Font.system(size: 9)
        /// Шрифт стрелки меню профилей.
        static let profileChevron = Font.system(size: 10, weight: .semibold)
        /// Шрифт стрелки меню объективов.
        static let lensChevron = Font.system(size: 9, weight: .semibold)
        /// Шрифт иконки открытия редактора профиля.
        static let editorIcon = Font.system(size: 24, weight: .light)
        /// Шрифт подписи AE/AF LOCK.
        static let focus = Font.system(size: 13, weight: .semibold, design: .monospaced)
        /// Шрифт числовых значений ISO и силы зерна.
        static let grainValue = Font.system(size: 13, design: .monospaced)
        /// Шрифт отметок шкалы ISO.
        static let grainTick = Font.system(size: 10, design: .monospaced)
        /// Шрифт подписей чёрной, средней и белой точек.
        static let levelTick = Font.system(size: 10, weight: .medium, design: .monospaced)
        /// Шрифт регуляторов редактора.
        static let editorControl = Font.system(size: 11, weight: .medium, design: .monospaced)
        /// Насыщенность надписи Save в заголовке профиля.
        static let saveWeight = Font.Weight.semibold
    }

    enum Camera {
        /// Отношение высоты видоискателя к его ширине в портретной ориентации.
        static let viewfinderHeightRatio: CGFloat = 4 / 3
        /// Боковой отступ строки режима, профиля и полосы EV.
        static let sideInset: CGFloat = 24
        /// Боковой отступ нижнего ряда с кнопкой спуска.
        static let shutterRowInset: CGFloat = 32
        /// Высота строки режима и размер кнопок вспышки, импортирования и наложения.
        static let modeRowHeight: CGFloat = 40
        /// Высота строки выбора профиля и статуса сохранения.
        static let profileRowHeight: CGFloat = 44
        /// Высота нижнего ряда со спуском и выбором объектива.
        static let shutterRowHeight: CGFloat = 104
        /// Диаметр спуска, также размер областей кнопок редактора и объектива.
        static let buttonSize: CGFloat = 64
        /// Диаметр наружного кольца спуска.
        static let shutterRingSize: CGFloat = 76
        /// Толщина наружного кольца спуска.
        static let shutterRingWidth: CGFloat = 2
        /// Прозрачность кнопки спуска, когда она недоступна.
        static let disabledShutterOpacity = 0.5
        /// Расстояние между элементами в строке режима.
        static let modeSpacing: CGFloat = 12
        /// Расстояние от иконки до надписи и стрелки режима.
        static let modeLabelSpacing: CGFloat = 5
        /// Расстояние от номера профиля до стрелки.
        static let profileLabelSpacing: CGFloat = 6
        /// Расстояние от значения увеличения до стрелки.
        static let lensLabelSpacing: CGFloat = 3
        /// Минимальный масштаб подписи, когда вместо кратности показано название объектива.
        static let lensLabelMinimumScale: CGFloat = 0.7
        /// Боковой внутренний отступ кнопки профиля.
        static let profileHorizontalPadding: CGFloat = 14
        /// Вертикальный внутренний отступ кнопки профиля.
        static let profileVerticalPadding: CGFloat = 9
        /// Расстояние между подписью EV, регулятором и значением.
        static let exposureSpacing: CGFloat = 12
        /// Ширина области для значения EV.
        static let exposureValueWidth: CGFloat = 42
        /// Боковой внутренний отступ полосы EV.
        static let exposureInnerInset: CGFloat = 16
        /// Высота полосы EV.
        static let exposureHeight: CGFloat = 52
        /// Промежуток от полосы EV до нижнего ряда.
        static let exposureBottomInset: CGFloat = 10
        /// Форма фона профиля, EV и AE/AF LOCK. Capsule скругляет края на половину высоты.
        static let pillShape = Capsule()
    }

    enum Focus {
        /// Ширина и высота рамки точки фокусировки.
        static let frameSize: CGFloat = 74
        /// Скругление углов рамки фокусировки.
        static let cornerRadius: CGFloat = 5
        /// Толщина линии рамки фокусировки.
        static let strokeWidth: CGFloat = 2
        /// Боковой отступ текста внутри подписи AE/AF LOCK.
        static let labelHorizontalInset: CGFloat = 12
        /// Вертикальный отступ текста внутри подписи AE/AF LOCK.
        static let labelVerticalInset: CGFloat = 6
        /// Расстояние подписи AE/AF LOCK от верхнего края видоискателя.
        static let labelTopInset: CGFloat = 14
    }

    enum Editor {
        /// Боковые поля содержимого панелей.
        static let sideInset: CGFloat = 20
        /// Верхний отступ заголовка редактора профиля.
        static let profileTopInset: CGFloat = 30
        /// Верхний отступ заголовка редактора двойной экспозиции.
        static let doubleExposureTopInset: CGFloat = 26
        /// Нижний отступ заголовка профиля перед областью прокрутки.
        static let profileHeaderBottomInset: CGFloat = 12
        /// Нижние поля содержимого в обеих панелях.
        static let contentBottomInset: CGFloat = 30
        /// Интервал между секциями и строками профиля и зерна.
        static let profileSpacing: CGFloat = 12
        /// Интервал в панели двойной экспозиции.
        static let doubleExposureSpacing: CGFloat = 16
        /// Интервал вокруг кнопок спуска и Save в заголовке профиля.
        static let headerButtonSpacing: CGFloat = 12
        /// Вертикальные отступы разделителей и отступ перед Reset.
        static let sectionInset: CGFloat = 8
        /// Интервал между строками ошибки и действиями повтора.
        static let retrySpacing: CGFloat = 10
        /// Расстояние между подписью, ползунком и значением в строке регулятора.
        static let sliderSpacing: CGFloat = 10
        /// Ширина подписи регулятора.
        static let sliderLabelWidth: CGFloat = 80
        /// Ширина числового значения регулятора.
        static let sliderValueWidth: CGFloat = 44
        /// Ширина значения задержки спуска вместе с единицей измерения.
        static let shutterDelayValueWidth: CGFloat = 64
    }

    enum Levels {
        /// Высота общей области гистограммы и живого кадра.
        static let displayHeight: CGFloat = 220
        /// Максимальная ширина переключателя «Гистограмма / Live View».
        static let displayPickerWidth: CGFloat = 230
        /// Толщина линий сетки, диагонали и рамки.
        static let graphStroke: CGFloat = 1
        /// Толщина кривой уровней.
        static let curveStroke: CGFloat = 2
        /// Число делений сетки по каждой оси.
        static let gridDivisions = 4
        /// Интервал между кнопками каналов.
        static let channelSpacing: CGFloat = 18
        /// Диаметр кнопки канала.
        static let channelSize: CGFloat = 28
        /// Толщина обводки выбранного канала.
        static let selectedChannelStroke: CGFloat = 4
        /// Толщина обводки невыбранного канала.
        static let channelStroke: CGFloat = 2
        /// Высота всей строки перетаскиваемых маркеров.
        static let handlesHeight: CGFloat = 36
        /// Толщина дорожки маркеров.
        static let trackHeight: CGFloat = 3
        /// Диаметр маркера. Его радиус также задаёт крайние точки перетаскивания.
        static let handleSize: CGFloat = 22
        /// Толщина тёмной обводки маркера.
        static let handleStroke: CGFloat = 2
    }
}
