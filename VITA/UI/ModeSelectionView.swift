import SwiftUI
import UIKit

/// Port of `fragment_mode_selection.xml` + `ModeSelectionFragment`.
///
/// The Android screen is a full-bleed `#1e3333` panel holding a `RadioGroup` whose
/// items are offset by `layout_marginLeft="100dp"` / `layout_marginTop="120dp"`.
/// Picking any item reports the mode to the host and closes the panel; `back` closes
/// without changing the mode.
///
/// This screen is static, so it is written declaratively.
struct ModeSelectionView: View {

    struct ModeEntry: Identifiable {
        let id: Int
        let title: String
    }

    /// Labels are quoted verbatim from `fragment_mode_selection.xml`.
    static let modeEntries: [ModeEntry] = [
        ModeEntry(id: 1, title: "Mode 1 (None)"),
        ModeEntry(id: 2, title: "Mode 2 (Random)"),
        ModeEntry(id: 3, title: "Mode 3 (Awake Dram)"),
        ModeEntry(id: 4, title: "Mode 4 (Relax Dram)"),
        ModeEntry(id: 5, title: "Mode 5 (Awake musicA)"),
        ModeEntry(id: 6, title: "Mode 6 (Awake musicB)"),
        ModeEntry(id: 7, title: "Mode 7 (Relax musicC)"),
        ModeEntry(id: 8, title: "Mode 8 (Relax MusicD)"),
        ModeEntry(id: 9, title: "Mode 9 (Awake PER)"),
        ModeEntry(id: 10, title: "Mode 10 (Relax PER)"),
        ModeEntry(id: 11, title: "Mode 11 (Front PPG + continuous vibration IMU)")
    ]

    /// Invoked with the picked mode. `back` dismisses without invoking it.
    var onModeSelected: (Int) -> Void
    var onBack: () -> Void

    @State private var selectedMode: Int?

    private static let background = Color(red: 0x1e / 255.0, green: 0x33 / 255.0, blue: 0x33 / 255.0)

    var body: some View {
        ZStack(alignment: .topLeading) {
            Self.background.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Self.modeEntries) { entry in
                        row(title: entry.title, isSelected: selectedMode == entry.id) {
                            selectedMode = entry.id
                            onModeSelected(entry.id)
                        }
                    }
                    row(title: "back", isSelected: false, action: onBack)
                }
                // Mirrors layout_marginLeft="100dp" / layout_marginTop="120dp".
                .padding(.leading, 100)
                .padding(.top, 120)
                .padding(.trailing, 16)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func row(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .foregroundColor(.white)
                Text(title)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .buttonStyle(.plain)
    }
}

/// Indirection so the SwiftUI root view can call back into the hosting controller,
/// which does not exist yet when the root view is built.
private final class ModeSelectionActions {
    var onSelect: (Int) -> Void = { _ in }
    var onBack: () -> Void = {}
}

/// UIKit wrapper so `MainViewController` can present the SwiftUI screen.
final class ModeSelectionHostingController: UIHostingController<ModeSelectionView> {

    private let actions: ModeSelectionActions

    /// Called with the selected mode after the screen dismisses itself.
    init(onModeSelected: @escaping (Int) -> Void) {
        let actions = ModeSelectionActions()
        self.actions = actions
        let rootView = ModeSelectionView(onModeSelected: { actions.onSelect($0) },
                                         onBack: { actions.onBack() })
        super.init(rootView: rootView)
        view.backgroundColor = UIColor(hexRGB: 0x1e3333)
        actions.onSelect = { [weak self] mode in
            guard let self = self else { return }
            self.dismiss(animated: true) { onModeSelected(mode) }
        }
        actions.onBack = { [weak self] in
            self?.dismiss(animated: true)
        }
    }

    @MainActor required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
