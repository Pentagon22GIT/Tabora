import ServiceManagement
import SwiftUI

struct SetupGuideView: View {
    @ObservedObject var guide: SetupGuide
    var narrow: Bool { guide.stage.panel != nil }
    var body: some View {
        VStack(spacing: 0) {
            if guide.firstRun {
                HStack {
                    ForEach(1...6, id: \.self) { index in
                        Capsule().fill(index <= guide.stage.step ? Color.accentColor : Color.secondary.opacity(0.22))
                            .frame(width: 16, height: 4)
                    }
                }.font(.caption).padding(.horizontal, 24).padding(.top, 34).padding(.bottom, 12)
            } else {
                Color.clear.frame(height: 36)
            }
            GeometryReader { space in
                ScrollView {
                    VStack(
                        alignment: narrow ? .leading : .center,
                        spacing: guide.stage == .sizes || guide.stage == .welcome ? 12 : 18
                    ) {
                        switch guide.stage {
                        case .welcome: welcome
                        case .permission: permission
                        case .control, .recording: instructions
                        case .desktop: desktop
                        case .options: options
                        case .sizes: sizes
                        case .finish: finish
                        }
                        if !guide.message.isEmpty {
                            Text(guide.message).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, narrow ? 22 : 34).padding(.vertical, 12)
                    .frame(
                        maxWidth: .infinity, minHeight: space.size.height,
                        alignment: narrow ? .topLeading : guide.stage == .welcome ? .top : .center)
                }.id(guide.stage)
            }
            Divider()
            HStack {
                if let previous {
                    Button(t("setup.back")) { guide.go(previous) }
                }
                Spacer()
                navigation.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }.controlSize(.large).padding(.horizontal, 22).padding(.vertical, 15)
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .disabled(guide.transitioning)
        .opacity(guide.transitioning ? 0 : 1)
        .animation(.easeOut(duration: guide.transitioning ? 0 : 0.2), value: guide.transitioning)
    }

    func t(_ key: String) -> String { guide.text(key) }

    var previous: SetupStage? {
        guard guide.firstRun else { return nil }
        switch guide.stage {
        case .permission: return .welcome
        case .control: return .permission
        case .desktop: return .permission
        case .options: return .desktop
        case .sizes: return .options
        default: return nil
        }
    }

    @ViewBuilder var navigation: some View {
        if guide.firstRun { initialNavigation } else { Button(t("common.done")) { guide.finish() } }
    }

    @ViewBuilder var initialNavigation: some View {
        switch guide.stage {
        case .welcome: Button(t("setup.continue")) { guide.go(.permission) }
        case .permission:
            Button(t(guide.trusted ? "setup.continue" : "guide.open")) { guide.go(guide.trusted ? .desktop : .control) }
        case .control: Button(t("setup.continue")) { guide.go(.desktop) }.disabled(!guide.trusted)
        case .desktop:
            Button(t(guide.tiles.allSatisfy { $0 == false } ? "setup.continue" : "guide.skip")) {
                guide.go(.options)
            }
        case .options:
            Button(t(guide.installed.isEmpty && guide.shouldRequestCapture ? "guide.request" : "setup.continue")) {
                if guide.installed.isEmpty { guide.completeChoices() } else { guide.go(.sizes) }
            }
        case .sizes:
            Button(t(guide.shouldRequestCapture ? "guide.request" : "setup.continue")) { guide.completeChoices() }
        case .recording: Button(t("guide.later")) { guide.go(.finish) }
        case .finish: Button(t("setup.finish")) { guide.finish() }
        }
    }

    func heading(_ title: String) -> some View {
        Text(title).font(.system(size: 22, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
    }
    func note(_ title: String) -> some View {
        Text(title).foregroundStyle(.secondary).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
    }

    var welcome: some View {
        Group {
            Image(systemName: "rectangle.split.2x1").font(.system(size: 44, weight: .medium)).foregroundStyle(
                Color.accentColor
            ).padding(.top, 8)
            heading(guide.text("setup.title"))
            VStack(alignment: .leading, spacing: 12) {
                Text(guide.text("setup.about"))
                ForEach(["privacy", "license", "patents"], id: \.self) { key in
                    Divider()
                    DetailRow(title: guide.text("setup." + key + "_title")) {
                        note(guide.text("setup." + key)).padding(.vertical, 6)
                    }
                }
            }.padding(16).background(
                Color(nsColor: InterfacePalette.settingsRow), in: RoundedRectangle(cornerRadius: 12))
            HStack(spacing: 10) {
                Text(t("settings.language.title"))
                Picker(t("settings.language.title"), selection: $guide.language) {
                    ForEach(AppLanguage.allCases, id: \.self) { language in
                        Text(language.displayName).tag(language)
                    }
                }.labelsHidden().fixedSize()
            }
        }
    }

    var permission: some View {
        Group {
            SetupDemo(scene: .assist, width: 288, playback: guide.playback)
            heading(t("guide.control"))
            note(t("guide.required")).frame(maxWidth: 390).multilineTextAlignment(.center)
            if guide.trusted { Label(t("guide.allowed"), systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
        }
    }

    var instructions: some View {
        let control = guide.stage == .control
        let panelKey =
            control
            ? WindowControlPermissionText.nameKey(for: ProcessInfo.processInfo.operatingSystemVersion)
            : "guide.recording"
        let name = t(panelKey)
        let app = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Tabora"
        return Group {
            heading(t(control ? "guide.control" : "guide.capture"))
            note(L10n.format("guide.path", name, language: guide.language))
            Text("1.  " + L10n.format("guide.allow", app, language: guide.language))
            Text("2.  " + t(panelKey == "guide.override" ? "guide.target" : "guide.enable"))
            Text("3.  " + t(control ? "guide.auth" : "guide.relaunch"))
            Divider()
            if control ? guide.trusted : guide.capture {
                Label(t("guide.allowed"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Label(t("guide.wait"), systemImage: "clock").foregroundStyle(.secondary)
                Button(t("guide.open")) { guide.openPanel(control ? .control : .recording) }
                DetailRow(title: t("guide.missing")) {
                    note(L10n.format("guide.add", app, language: guide.language))
                    Button(t("guide.finder")) {
                        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                    }
                }
            }
        }
    }

    var desktop: some View {
        let done = guide.tiles.filter { $0 == false }.count
        return Group {
            heading(t("guide.adjust"))
            note(t("guide.conflicts"))
            VStack(alignment: .leading, spacing: 14) {
                ForEach(SetupSystemPanel.labels.indices, id: \.self) { i in
                    if i == 3 {
                        Divider()
                        Text("Mission Control").font(.headline)
                    }
                    let state = guide.tiles[i]
                    Label {
                        Text(t(SetupSystemPanel.labels[i])).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(
                            systemName: state == false
                                ? "checkmark.circle.fill" : state == nil ? "questionmark.circle" : "circle"
                        )
                        .foregroundStyle(state == false ? Color.green : .secondary)
                    }
                }
            }
            HStack {
                ProgressView(value: Double(done), total: 4)
                Text("\(done) / 4").monospacedDigit()
            }
            if guide.tiles.contains(nil) {
                note(t("guide.check"))
                Button(t("guide.open")) { guide.openPanel(.desktop) }
            }
        }
    }

    func feature<V: View>(_ title: String, _ detail: String, _ selection: Binding<Bool>, @ViewBuilder sample: () -> V)
        -> some View
    {
        HStack(spacing: 18) {
            sample().frame(width: 108, height: 78)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline)
                note(detail).font(.callout)
            }
            Spacer(minLength: 0)
            Toggle(title, isOn: selection).labelsHidden().toggleStyle(.switch)
        }
    }

    var options: some View {
        Group {
            heading(t("guide.options"))
            VStack(spacing: 9) {
                feature(t("settings.general.show_window_previews"), t("guide.preview"), $guide.wantsCapture) {
                    SetupDemo(scene: .subdivide, width: 108, playback: guide.playback)
                }
                Divider()
                feature(t("settings.general.launch_at_login"), t("guide.login"), $guide.login) {
                    Image(systemName: "person.crop.circle").font(.system(size: 32)).foregroundStyle(.secondary)
                }
                .onChange(of: guide.login) { _ in guide.loginError = false }
                if guide.loginError {
                    Text(t("settings.general.launch_at_login.error.title") + " " + t("guide.login_error"))
                        .font(.callout).foregroundStyle(.red)
                }
                Divider()
                feature(t("settings.gesture.title"), t("settings.gesture.note"), $guide.gestures) { SetupGestureDemo(playback: guide.playback) }
                if guide.migrationAvailable {
                    Divider()
                    feature(t("settings.experimental.group_migration.checkbox"), t("guide.migration"), $guide.migration)
                    {
                        SetupDemo(scene: .migration, width: 108, playback: guide.playback)
                    }
                }
            }
        }
    }

    var sizes: some View {
        Group {
            heading(t("guide.sizes"))
            SetupDemo(scene: .comparison, width: 200, playback: guide.playback)
            VStack(alignment: .leading, spacing: 8) {
                note(t("guide.minimum"))
                note(t("guide.presets"))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            VStack(alignment: .leading, spacing: 7) {
                Text(t("guide.apps")).font(.headline)
                ForEach(guide.installed, id: \.id) { app in
                    Divider()
                    Toggle(
                        isOn: Binding(
                            get: { guide.selected.contains(app.id) },
                            set: { value in
                                if value { guide.selected.insert(app.id) } else { guide.selected.remove(app.id) }
                            })
                    ) {
                        HStack {
                            Image(nsImage: app.icon).resizable().frame(width: 24, height: 24)
                            Text(app.name)
                        }
                    }.toggleStyle(.checkbox)
                }
            }.padding(16).background(
                Color(nsColor: InterfacePalette.settingsRow), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    var finish: some View {
        Group {
            heading(t("guide.finish"))
            SetupDemo(scene: .menu, width: 268, playback: guide.playback)
            note(t("guide.menu")).frame(maxWidth: 380).multilineTextAlignment(.center)
            if guide.login && SMAppService.mainApp.status == .requiresApproval {
                Button(t("guide.approve")) { SMAppService.openSystemSettingsLoginItems() }
            }
            if guide.wantsCapture {
                if guide.capture {
                    Label(t("guide.capture") + " · " + t("guide.allowed"), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    note(t("guide.restart"))
                    Button(t("guide.capture")) { guide.go(.recording) }
                }
            }
        }
    }
}

private struct DetailRow<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: expanded)
                    Text(title)
                }
                .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(DetailButtonStyle())
            .accessibilityValue(Text(expanded ? "−" : "+"))
            if expanded { content() }
        }
    }
}

private struct DetailButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle())
    }
}
