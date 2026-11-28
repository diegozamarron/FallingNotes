// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Diego Zamarron
import SwiftUI

// MARK: - Building blocks

/// A rounded panel with a small icon + title, used for each section of the sidebar.
struct Card<Accessory: View, Content: View>: View {
    let title: String
    let icon: String
    let accessory: Accessory
    let content: Content

    init(_ title: String, icon: String, @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text(title.uppercased())
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                accessory
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }
}

extension Card where Accessory == EmptyView {
    init(_ title: String, icon: String, @ViewBuilder content: () -> Content) {
        self.init(title, icon: icon, accessory: { EmptyView() }, content: content)
    }
}

/// A label on the left, a control on the right.
struct SettingRow<Control: View>: View {
    let label: String
    let control: Control
    init(_ label: String, @ViewBuilder control: () -> Control) {
        self.label = label
        self.control = control()
    }
    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(.system(size: 12.5))
            Spacer(minLength: 8)
            control
        }
    }
}

/// The small rounded tile behind the eye / speaker buttons.
struct IconBadge: View {
    let systemImage: String
    var tint: Color? = nil          // nil = neutral
    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(tint ?? Color.primary.opacity(0.7))
            .frame(width: 28, height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill((tint ?? Color.primary).opacity(tint == nil ? 0.07 : 0.17)))
    }
}

/// Checkbox-style selection dot.
struct SelectDot: View {
    let selected: Bool
    var partial = false
    var body: some View {
        Image(systemName: selected ? "checkmark.circle.fill" : partial ? "minus.circle.fill" : "circle")
            .font(.system(size: 16))
            .foregroundStyle(selected || partial ? Color.accentColor : Color.primary.opacity(0.3))
    }
}

/// Menu for how notes appear in the video. `look` is nil when the instruments it controls differ.
struct LookMenu: View {
    let look: PartLook?
    let onPick: (PartLook) -> Void

    var body: some View {
        Menu {
            ForEach(PartLook.allCases) { option in
                Button { onPick(option) } label: {
                    Label(option.label, systemImage: look == option ? "checkmark" : option.icon)
                }
            }
        } label: {
            IconBadge(systemImage: look?.icon ?? "circle.dashed", tint: tint)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Notes in the video: \(look?.label ?? "mixed")")
    }

    private var tint: Color? {
        switch look {
        case .faint: return .orange
        case .hidden: return .gray
        case .shown: return nil
        case nil: return .purple
        }
    }
}

/// The small lettered tile used for Mute (M) and Solo (S), like on a mixing desk. `lit` is nil when the instruments it
/// controls differ.
struct LetterBadge: View {
    let letter: String
    let lit: Bool?
    let tint: Color

    var body: some View {
        Text(letter)
            .font(.system(size: 11.5, weight: .bold, design: .rounded))
            .foregroundStyle(lit == true ? Color.black.opacity(0.8) : lit == nil ? Color.purple : Color.primary.opacity(0.55))
            .frame(width: 24, height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(lit == true ? tint : lit == nil ? Color.purple.opacity(0.17) : Color.primary.opacity(0.07)))
    }
}

/// M: silences the instrument in the audio (it can still be seen). `audible` is nil when the instruments it controls differ.
struct MuteButton: View {
    let audible: Bool?
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) { LetterBadge(letter: "M", lit: audible.map { !$0 }, tint: .orange) }
            .buttonStyle(.plain)
            .help(audible == false ? "Unmute (select instruments and press M)" : "Mute in the audio (select instruments and press M)")
    }
}

/// S: while any instrument is soloed, only the soloed ones are heard.
struct SoloButton: View {
    let solo: Bool?
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) { LetterBadge(letter: "S", lit: solo, tint: .yellow) }
            .buttonStyle(.plain)
            .help(solo == true ? "Stop soloing (select instruments and press S)" : "Solo: hear only the soloed instruments (select instruments and press S)")
    }
}

/// Slider plus a box to type an exact percentage (0-150).
struct VolumeControl: View {
    let value: Double
    let onChange: (Double) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "speaker.fill").font(.system(size: 10)).foregroundStyle(.secondary)
            Slider(value: Binding(get: { value }, set: onChange), in: 0...1.5)
                .controlSize(.small)
            TextField("", value: Binding(
                get: { Int((value * 100).rounded()) },
                set: { onChange(Double(min(max($0, 0), 150)) / 100) }),
                      format: .number.precision(.fractionLength(0)))
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .controlSize(.small)
                .monospacedDigit()
                .frame(width: 46)
            Text("%").font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Sidebar

struct SettingsView: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                SongCard()
                InstrumentsCard()
                SoundCard()
                LookCard()
                ExportCard()
                CreditFooter()
            }
            .padding(14)
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }
}

/// A small credit at the bottom of the sidebar.
struct CreditFooter: View {
    private var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev" }

    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 4) {
                Text("Made by Diego Zamarron")
                    .foregroundStyle(.secondary)
                Text("·").foregroundStyle(.tertiary)
                Link("zamarron.com", destination: URL(string: "https://zamarron.com")!)
            }
            .font(.system(size: 11, weight: .medium))
            HStack(spacing: 4) {
                Text("Version \(version)")
                Text("·")
                Link("Source & license", destination: URL(string: "https://github.com/diegozamarron/FallingNotes")!)
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
        .padding(.bottom, 2)
    }
}

struct SongCard: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.30, green: 0.60, blue: 0.98),
                                                  Color(red: 0.47, green: 0.84, blue: 0.27)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "pianokeys").font(.system(size: 19, weight: .semibold)).foregroundStyle(.white)
            }
            .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(subtitle).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button { model.openPanel() } label: {
                if model.song == nil { Label("Open…", systemImage: "folder") } else { Image(systemName: "folder") }
            }
            .controlSize(.small)
            .help("Open a different MIDI file (⌘O)")
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }

    private var title: String {
        model.song?.url.deletingPathExtension().lastPathComponent ?? "No song loaded"
    }

    private var subtitle: String {
        guard let song = model.song else { return "Open or drop a MIDI file" }
        return "\(song.notes.count.formatted()) notes · \(formatClock(song.duration)) · \(song.parts.count) instruments"
    }
}

// MARK: - Instruments

struct InstrumentsCard: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if model.song != nil {
            Card("Instruments", icon: "music.note.list", accessory: {
                HStack(spacing: 6) {
                    Button("Select all") { model.selectAll() }
                    Button { model.autoGroup() } label: { Label("Auto-group", systemImage: "wand.and.stars") }
                        .help("Group instruments by family: strings, keys, brass…")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }) {
                VStack(spacing: 10) {
                    if !model.selection.isEmpty { SelectionBar() }
                    ForEach(model.groups) { group in GroupSection(group: group) }
                    ForEach(model.ungroupedParts, id: \.self) { i in PartRow(index: i) }
                }
            }
        }
    }
}

/// Appears while instruments are selected: one set of controls that changes all of them.
struct SelectionBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let idx = model.selectedIndices
        let colors = idx.compactMap { model.parts.indices.contains($0) ? model.parts[$0].color : nil }
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("\(idx.count) selected").font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 4)
                Button { model.createGroup(from: idx) } label: { Label("Group", systemImage: "rectangle.3.group") }
                    .help("Put the selected instruments in a group")
                if idx.contains(where: { model.groupIndex(containing: $0) != nil }) {
                    Button("Ungroup") { model.removeFromGroups(idx) }
                }
                Button { model.clearSelection() } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear the selection")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            HStack(spacing: 8) {
                Text("Change all:").font(.system(size: 11.5)).foregroundStyle(.secondary)
                ColorChoiceButton(
                    selection: Binding(get: { model.commonColor(idx) ?? colors.first ?? .gray },
                                       set: { model.setColor(idx, $0) }),
                    presets: Palette.named, diameter: 22,
                    mixed: model.commonColor(idx) == nil ? colors : [])
                LookMenu(look: model.commonLook(idx)) { model.setLook(idx, $0) }
                MuteButton(audible: model.commonAudible(idx)) {
                    model.setAudible(idx, !(model.commonAudible(idx) ?? false))
                }
                SoloButton(solo: model.commonSolo(idx)) {
                    model.setSolo(idx, !(model.commonSolo(idx) ?? false))
                }
                Spacer(minLength: 0)
            }
            InstrumentButton(program: model.commonProgram(idx)) { model.setProgram(idx, $0) }
            VolumeControl(value: model.averageVolume(idx)) { model.scaleVolumes(idx, toAverage: $0) }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.accentColor.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.accentColor.opacity(0.35)))
    }
}

/// A named group: its own controls change every member; members can still be adjusted one by one.
struct GroupSection: View {
    @EnvironmentObject var model: AppModel
    let group: PartGroup

    var body: some View {
        let members = model.ordered(group.members.filter { model.parts.indices.contains($0) })
        let memberSet = Set(members)
        let allSelected = memberSet.isSubset(of: model.selection)
        let someSelected = !memberSet.isDisjoint(with: model.selection)
        let colors = members.map { model.parts[$0].color }

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button { model.toggleSelection(of: group) } label: {
                    SelectDot(selected: allSelected, partial: someSelected && !allSelected)
                }
                .buttonStyle(.plain)
                .help("Select every instrument in this group")

                Button { withAnimation(.easeInOut(duration: 0.15)) { model.toggleCollapsed(group.id) } } label: {
                    Image(systemName: group.collapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary).frame(width: 12)
                }
                .buttonStyle(.plain)

                TextField("Group name", text: Binding(get: { group.name }, set: { model.renameGroup(group.id, to: $0) }))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, weight: .semibold))

                Text("\(members.count)")
                    .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))

                ColorChoiceButton(
                    selection: Binding(get: { model.commonColor(members) ?? colors.first ?? .gray },
                                       set: { model.setColor(members, $0) }),
                    presets: Palette.named, diameter: 22,
                    mixed: model.commonColor(members) == nil ? colors : [])
                LookMenu(look: model.commonLook(members)) { model.setLook(members, $0) }
                MuteButton(audible: model.commonAudible(members)) {
                    model.setAudible(members, !(model.commonAudible(members) ?? false))
                }
                SoloButton(solo: model.commonSolo(members)) {
                    model.setSolo(members, !(model.commonSolo(members) ?? false))
                }
                Menu {
                    Button("Move Up") { model.nudgeGroup(group.id, by: -1) }
                        .disabled(model.groups.first?.id == group.id)
                    Button("Move Down") { model.nudgeGroup(group.id, by: 1) }
                        .disabled(model.groups.last?.id == group.id)
                    Divider()
                    Button("Select members") { model.selection.formUnion(memberSet) }
                    Button("Ungroup", role: .destructive) { model.ungroup(group.id) }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 12, weight: .bold)).foregroundStyle(.secondary)
                        .frame(width: 20, height: 26)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }

            if !group.collapsed {
                VolumeControl(value: model.averageVolume(members)) { model.scaleVolumes(members, toAverage: $0) }
                    .help("Moves the whole group up or down, keeping the balance between its instruments")
                VStack(spacing: 6) {
                    ForEach(members, id: \.self) { PartRow(index: $0) }
                }
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    Capsule().fill(Color.accentColor.opacity(0.35)).frame(width: 2)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.accentColor.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.accentColor.opacity(0.2)))
    }
}

struct PartRow: View {
    @EnvironmentObject var model: AppModel
    let index: Int
    @State private var expanded = false
    @State private var dropTarget = false

    var body: some View {
        if let song = model.song, model.parts.indices.contains(index), song.parts.indices.contains(index) {
            let part = song.parts[index]
            let state = model.parts[index]
            let selected = model.isSelected(index)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                        .frame(width: 12, height: 26)
                        .contentShape(Rectangle())
                        .draggable("part:\(index)") {
                            Text(model.displayName(index)).font(.system(size: 13, weight: .semibold))
                                .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
                        }
                        .help("Drag to change the order. Higher in the list = drawn on top where instruments overlap, and listed first in the key.")
                    Button { model.toggleSelected(index) } label: { SelectDot(selected: selected) }
                        .buttonStyle(.plain)
                        .help("Select")

                    ColorChoiceButton(selection: $model.parts[index].color, presets: Palette.named, diameter: 22)
                        .disabled(part.isDrums)

                    Button { withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() } } label: {
                        HStack(spacing: 4) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(model.displayName(index))
                                    .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                Text(subtitle(part))
                                    .font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 2)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(expanded ? 90 : 0))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Show instrument and volume")

                    LookMenu(look: state.look) { model.setLook(index, $0) }
                    MuteButton(audible: state.audible) { model.setAudible(index, !state.audible) }
                    SoloButton(solo: state.solo) { model.setSolo(index, !state.solo) }
                }

                if expanded {
                    TextField("Title in the key", text: Binding(get: { model.parts[index].title },
                                                                set: { model.setTitle(index, $0) }),
                              prompt: Text(part.isDrums ? "Drums" : GM.names[state.program]))
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                    if !part.isDrums {
                        InstrumentButton(program: state.program) { model.setProgram(index, $0) }
                    }
                    VolumeControl(value: state.volume) { model.setVolume(index, $0) }
                        .opacity(model.effectiveAudible(index) ? 1 : 0.45)
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.045)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(dropTarget ? Color.accentColor : selected ? Color.accentColor.opacity(0.5) : Color.clear, lineWidth: dropTarget ? 2 : 1))
            .dropDestination(for: String.self) { items, _ in
                guard let item = items.first, item.hasPrefix("part:"), let from = Int(item.dropFirst(5)),
                      model.canReorder(from, with: index) else { return false }
                model.move(from, onto: index)
                return true
            } isTargeted: { dropTarget = $0 }
            .contextMenu {
                Button("Move Up") { model.nudge(index, by: -1) }.disabled(!model.canNudge(index, by: -1))
                Button("Move Down") { model.nudge(index, by: 1) }.disabled(!model.canNudge(index, by: 1))
            }
        }
    }

    /// Kept short so it fits next to the buttons: the track's name, then how many notes it plays.
    private func subtitle(_ part: Part) -> String {
        [part.trackName, "\(part.noteCount) notes"].compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - Sound, look, export

struct SoundCard: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Card("Sound", icon: "waveform") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "music.quarternote.3").foregroundStyle(.secondary)
                    Text(model.soundFont?.lastPathComponent ?? "Built-in macOS sounds")
                        .font(.system(size: 12.5)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Button("Soundfont…") { model.chooseSoundFont() }
                    if model.soundFont != nil { Button("Reset") { model.setSoundFont(nil) } }
                }
                .controlSize(.small)
                if model.song != nil { OwnAudioSection() }
                if model.song != nil { TransposeSpeedSection() }
                if model.song != nil && model.customAudio == nil {
                    Button { model.resetInstruments() } label: {
                        Label("Reset instruments to the MIDI file's", systemImage: "arrow.counterclockwise")
                    }
                    .controlSize(.small)
                }
            }
        }
    }
}

/// Move the whole song up or down, or play it faster or slower. Both apply to the preview and the video.
struct TransposeSpeedSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let locked = model.customAudio != nil
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            SettingRow("Transpose") {
                Text(model.transpose == 0 ? "off" : "\(model.transpose > 0 ? "+" : "")\(model.transpose) semitones")
                    .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                Stepper("", value: Binding(get: { model.transpose }, set: { model.setTranspose($0) }), in: -24...24)
                    .labelsHidden().controlSize(.small)
            }
            SettingRow("Speed") {
                Text("\(Int((model.tempo * 100).rounded()))%")
                    .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                Stepper("", value: Binding(get: { model.tempo }, set: { model.setTempo(($0 * 100).rounded() / 100) }),
                        in: 0.25...4, step: 0.05)
                    .labelsHidden().controlSize(.small)
            }
            .help("Plays the whole song faster or slower; the video gets shorter or longer to match.")
        }
        .disabled(locked)
        .help(locked ? "Off while your own audio is used: a recording can't be transposed or sped up here." : "")
    }
}

/// Use a recording (say, exported from MuseScore from the same MIDI file) instead of the built-in sounds.
struct OwnAudioSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack(spacing: 8) {
                Image(systemName: "waveform.badge.plus").foregroundStyle(.secondary)
                Text(model.customAudio?.url.lastPathComponent ?? "Your own audio")
                    .font(.system(size: 12.5)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Button(model.customAudio == nil ? "Choose…" : "Change…") { model.chooseAudio() }
                    .help("Use a recording of this song (for example exported from MuseScore from the same MIDI file) instead of the built-in sounds")
                if model.customAudio != nil { Button("Remove") { model.setCustomAudio(nil) } }
            }
            .controlSize(.small)
            if let custom = model.customAudio {
                SettingRow("Nudge") {
                    TextField("", value: Binding(get: { custom.offset }, set: { model.setAudioOffset($0) }),
                              format: .number.precision(.fractionLength(0...2)))
                        .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
                        .frame(width: 60).controlSize(.small)
                    Text("seconds").font(.system(size: 11)).foregroundStyle(.secondary)
                    Stepper("", value: Binding(get: { custom.offset }, set: { model.setAudioOffset($0) }), in: -10...10, step: 0.05)
                        .labelsHidden().controlSize(.small)
                }
                .help("Plays instead of the instrument sounds, starting with the first beat of the MIDI file. Nudge it if it's slightly early or late.")
            }
        }
    }
}

/// One of the three video styles, as a tile with an icon.
struct VisualModeButton: View {
    let mode: VisualMode
    @Binding var selection: VisualMode

    private var icon: String {
        switch mode {
        case .simple: return "square.grid.2x2"
        case .polished: return "sparkle"
        case .cinematic: return "wand.and.stars"
        }
    }

    var body: some View {
        let selected = selection == mode
        Button { selection = mode } label: {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 15, weight: .medium))
                Text(mode.label).font(.system(size: 11, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.75))
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(selected ? Color.accentColor : Color.primary.opacity(0.07)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(mode.detail)
    }
}

/// A collapsible group for the settings most people leave alone. Whether it is open is remembered.
struct AdvancedSection<Content: View>: View {
    @AppStorage private var open: Bool
    let content: Content

    init(_ key: String, @ViewBuilder content: () -> Content) {
        _open = AppStorage(wrappedValue: false, key)
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { withAnimation(.easeInOut(duration: 0.15)) { open.toggle() } } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(open ? 90 : 0))
                    Text("Advanced").font(.system(size: 12, weight: .medium))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open { VStack(spacing: 10) { content } }
        }
    }
}

/// A slider with its value written next to it.
struct ValueSlider: View {
    let value: Binding<Double>
    let range: ClosedRange<Double>
    let format: (Double) -> String

    var body: some View {
        HStack(spacing: 6) {
            Slider(value: value, in: range).frame(width: 130).controlSize(.small)
            Text(format(value.wrappedValue))
                .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary).frame(width: 36, alignment: .trailing)
        }
    }
}

struct SwitchRow: View {
    let label: String
    let isOn: Binding<Bool>
    var body: some View {
        SettingRow(label) { Toggle("", isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.small) }
    }
}

/// Saved looks: apply one, save the current one, delete one.
struct PresetsMenu: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Menu {
            ForEach(model.presetNames, id: \.self) { name in
                Button(name) { model.applyPreset(name) }
            }
            if !model.presetNames.isEmpty { Divider() }
            Button("Save Current Look…") { model.saveLookAsPreset() }
            if !model.presetNames.isEmpty {
                Menu("Delete") {
                    ForEach(model.presetNames, id: \.self) { name in Button(name, role: .destructive) { model.deletePreset(name) } }
                }
            }
        } label: {
            Label("Presets", systemImage: "square.stack")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .controlSize(.small)
        .help("Save the style, extras and export choices under a name, and bring them back with one click")
    }
}

struct LookCard: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Card("Look", icon: "paintbrush", accessory: { PresetsMenu() }) {
            VStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Video style").font(.system(size: 12.5))
                    HStack(spacing: 6) {
                        ForEach(VisualMode.allCases) { VisualModeButton(mode: $0, selection: $model.visualMode) }
                    }
                }
                SettingRow("Background") {
                    if model.loadingBackground {
                        ProgressView().controlSize(.small)
                    } else if let media = model.backgroundMedia {
                        Text(media.url.lastPathComponent).font(.system(size: 11)).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).frame(maxWidth: 110)
                        Button { model.clearBackground() } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove the background picture or video")
                    }
                    Button { model.chooseBackground() } label: { Image(systemName: "photo") }
                        .controlSize(.small)
                        .help("Show a picture or a short video behind the notes. A video repeats when it is shorter than the song.")
                    ColorChoiceButton(selection: $model.background, presets: Palette.backgrounds, diameter: 22)
                }
                if model.backgroundMedia != nil {
                    SettingRow("Background dimming") {
                        ValueSlider(value: $model.backgroundDim, range: 0...0.95) { "\(Int(($0 * 100).rounded()))%" }
                    }
                }
                AdvancedSection("advancedLook") { LookAdvanced() }
            }
        }
    }
}

struct LookAdvanced: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        SettingRow("Fall time") { ValueSlider(value: $model.fallSeconds, range: 1...3) { String(format: "%.1fs", $0) } }
        if model.visualMode != .simple {
            SettingRow("Key fade") {
                ValueSlider(value: $model.keyFade, range: 0...1.5) { $0 < 0.05 ? "off" : String(format: "%.1fs", $0) }
            }
            .help("How long a key takes to fade out after its note ends")
        }
        SettingRow("Faint opacity") {
            ValueSlider(value: $model.faintOpacity, range: 0.1...0.7) { "\(Int(($0 * 100).rounded()))%" }
        }
        .help("How visible the instruments set to faint are")
        SettingRow("Keyboard") {
            Picker("", selection: $model.keyboard) {
                ForEach(KeyboardRange.allCases) { Text($0.label).tag($0) }
            }
            .labelsHidden().fixedSize()
        }
        .help("Notes outside the keyboard aren't shown")
        SwitchRow(label: "Glow on active notes", isOn: $model.glow)
        SwitchRow(label: "Brightness follows velocity", isOn: $model.velocityBrightness)
            .help("Softly played notes are dimmer, hard ones brighter")
        SwitchRow(label: "Measure and beat lines", isOn: $model.measureLines)
            .help("Faint lines at every beat, stronger at every measure, from the file's time signature")
        SwitchRow(label: "Note names on the keys", isOn: $model.noteNames)
        SwitchRow(label: "Show a key", isOn: $model.showKey)
            .help("Lists each visible instrument with its colour, in the order of the instrument list")
        if model.showKey {
            SettingRow("Key position") {
                Picker("", selection: $model.keyCorner) {
                    ForEach(LegendCorner.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 140).controlSize(.small)
            }
        }
        SwitchRow(label: "Title at the start", isOn: $model.showTitleCard)
            .help("Fades in over the first seconds of the video. The text is remembered for each song.")
        if model.showTitleCard {
            TextField("Title", text: $model.cardTitle).textFieldStyle(.roundedBorder).controlSize(.small)
            TextField("Subtitle (composer, arranger…)", text: $model.cardSubtitle).textFieldStyle(.roundedBorder).controlSize(.small)
            SettingRow("Shown for") { ValueSlider(value: $model.cardSeconds, range: 2...15) { String(format: "%.0fs", $0) } }
        }
        SwitchRow(label: "Watermark", isOn: $model.showWatermark)
            .help("A line of text, a logo, or both, in a corner for the whole video")
        if model.showWatermark {
            TextField("Text", text: $model.watermarkText).textFieldStyle(.roundedBorder).controlSize(.small)
            SettingRow("Logo") {
                if model.watermarkLogo != nil {
                    Text(URL(fileURLWithPath: model.watermarkLogoID).lastPathComponent)
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).frame(maxWidth: 110)
                    Button { model.setLogo(path: nil) } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
                Button("Choose…") { model.chooseLogo() }.controlSize(.small)
            }
            SettingRow("Corner") {
                Picker("", selection: $model.watermarkCorner) {
                    ForEach(ScreenCorner.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden().fixedSize()
            }
        }
    }
}

/// How much of the song to export.
struct ExportRangeSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Range").font(.system(size: 12.5))
                Spacer(minLength: 4)
                Button("Start here") { model.setRangeIn(model.videoTime()) }
                    .help("Start the video at the playhead (I)")
                Button("End here") { model.setRangeOut(model.videoTime()) }
                    .help("End the video at the playhead (O)")
                Button { model.clearRange() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .disabled(model.rangeIn == nil && model.rangeOut == nil)
                    .help("Export the whole song")
            }
            .controlSize(.small)
            Text(rangeText).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
            if model.anySolo {
                Label("Solo is on: only the soloed instruments will be heard in the video.", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var rangeText: String {
        guard model.rangeIn != nil || model.rangeOut != nil else { return "The whole song" }
        func f(_ t: Double) -> String { formatClock(max(0, t - Song.leadIn)) }
        return "From \(f(model.rangeIn ?? 0)) to \(model.rangeOut.map(f) ?? "the end")"
    }
}

struct ExportAdvanced: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        SwitchRow(label: "Include audio", isOn: $model.includeAudio)
        SettingRow("Encoding") {
            Picker("", selection: $model.encodingMode) {
                ForEach(EncodingMode.allCases) { Text($0.label(for: model.codec)).tag($0) }
            }
            .labelsHidden().fixedSize()
        }
        .help("Best quality encodes on the CPU (x264 for H.264, x265 for HEVC): the smallest files for the quality, and the grain that prevents banding stays intact. Hardware uses the Mac's video encoder: it keeps the CPU cool and quiet, files are larger, and it is faster for HEVC but slower for H.264.")
        SettingRow("End padding") { ValueSlider(value: $model.tailSeconds, range: 0...10) { String(format: "%.1fs", $0) } }
            .help("How long the video stays after the last note")
        SettingRow("Master volume") { ValueSlider(value: $model.masterVolume, range: 0...1.5) { "\(Int(($0 * 100).rounded()))%" } }
        SettingRow("Fade in") { ValueSlider(value: $model.fadeIn, range: 0...10) { $0 < 0.05 ? "off" : String(format: "%.1fs", $0) } }
            .help("Fades the exported audio in from silence")
        SettingRow("Fade out") { ValueSlider(value: $model.fadeOut, range: 0...10) { $0 < 0.05 ? "off" : String(format: "%.1fs", $0) } }
            .help("Fades the exported audio out to silence at the end")
        if model.song != nil {
            HStack(spacing: 8) {
                Button { model.exportAudio() } label: {
                    Label(model.exportingAudio ? "Saving…" : "Audio Only…", systemImage: "waveform").frame(maxWidth: .infinity)
                }
                .disabled(model.exportingAudio)
                .help("Save just the sound for the chosen range, as .m4a or .wav")
                Button { model.saveFrame() } label: {
                    Label("Frame as PNG…", systemImage: "photo").frame(maxWidth: .infinity)
                }
                .help("Save the picture on screen at the export size (⇧⌘S), for a thumbnail")
            }
            .controlSize(.small)
        }
    }
}

struct ExportCard: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Card("Export", icon: "square.and.arrow.up") {
            VStack(spacing: 10) {
                SettingRow("Size") {
                    Picker("", selection: $model.resolution) {
                        ForEach(Resolution.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
                SettingRow("Frame rate") {
                    Picker("", selection: $model.fps) {
                        Text("30 fps").tag(30)
                        Text("60 fps").tag(60)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 130)
                }
                SettingRow("Codec") {
                    Picker("", selection: $model.codec) {
                        ForEach(VideoCodec.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
                if model.song != nil { ExportRangeSection() }
                AdvancedSection("advancedExport") { ExportAdvanced() }

                if let song = model.song, model.exportProgress == nil {
                    let o = model.exportOptions
                    let bytes = ByteCountFormatter.string(fromByteCount: Int64(o.estimatedBytes(of: song)), countStyle: .file)
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle").foregroundStyle(.secondary)
                        Text("\(formatClock(o.window(total: song.totalDuration).length)) · \(o.frameCount(of: song).formatted()) frames · up to \(bytes)"
                             + (model.estimatedRenderSeconds().map { " · renders in about \(formatClock($0))" } ?? ""))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 11))
                }

                if let p = model.exportProgress, let start = model.exportStart {
                    if let job = model.currentJob {
                        Text(job.name).font(.system(size: 11, weight: .medium)).lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ExportProgressView(progress: p, start: start, videoStart: model.exportVideoStart,
                                       totalFrames: model.currentJob.map { $0.options.frameCount(of: $0.song) } ?? 0)
                    HStack {
                        Button { model.startExport() } label: { Label("Add to Queue…", systemImage: "text.badge.plus") }
                            .controlSize(.small).disabled(model.song == nil)
                            .help("Queue another export with the current settings. It starts when this one finishes.")
                        Spacer(minLength: 0)
                        Button("Cancel") { model.cancelExport() }.controlSize(.small)
                    }
                } else {
                    Button { model.startExport() } label: {
                        Label("Export Video…", systemImage: "film").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(model.song == nil)
                }
                if !model.exportQueue.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Up next (\(model.exportQueue.count))").font(.system(size: 11, weight: .semibold))
                            Spacer(minLength: 0)
                            Button("Clear") { model.clearQueue() }.controlSize(.mini)
                        }
                        ForEach(Array(model.exportQueue.enumerated()), id: \.element.id) { i, job in
                            HStack(spacing: 6) {
                                Text("\(i + 1)").foregroundStyle(.secondary).frame(width: 14)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(job.name).lineLimit(1).truncationMode(.middle)
                                    Text("\(job.options.resolution.label) · \(job.options.fps) fps · \(job.style.mode.label)")
                                        .font(.system(size: 10)).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                Button { model.removeQueued(job.id) } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove from the queue")
                            }
                        }
                    }
                    .font(.system(size: 11))
                }
                if model.cacheBytes > 1_000_000 {
                    HStack(spacing: 6) {
                        Image(systemName: "externaldrive").foregroundStyle(.secondary)
                        Text("Saved video pieces: \(ByteCountFormatter.string(fromByteCount: model.cacheBytes, countStyle: .file)) (re-exports reuse what hasn't changed)")
                            .foregroundStyle(.secondary).lineLimit(2)
                        Spacer(minLength: 0)
                        Button("Clear") { model.clearCache() }.controlSize(.mini)
                    }
                    .font(.system(size: 11))
                }
                if let summary = model.lastExportSummary {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text(summary).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        if let url = model.lastExport {
                            Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                                .controlSize(.mini)
                        }
                    }
                    .font(.system(size: 11))
                }
            }
        }
    }
}
