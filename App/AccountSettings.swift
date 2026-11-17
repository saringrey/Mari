import SwiftUI
import AppKit

/// The identity Mari shows in the sidebar and in Settings. The values live in
/// UserDefaults so every avatar reads the same picture, name and colour.
enum AccountProfile {
    static let defaultName = NSUserName()

    /// A small palette that reads on both the deep and raised surfaces.
    static let colors: [Int] = [
        0xA99BDD, 0x7CC4DE, 0x7FD9B0, 0xE9C98A,
        0xE8813F, 0xE99BB8, 0xF062A6, 0xB6F5B0,
    ]

    static let symbols: [(name: String, symbol: String)] = [
        ("Monogram", ""),
        ("Person", "person.crop.circle"),
        ("Leaf", "leaf"),
        ("Wave", "water.waves"),
        ("Flame", "flame"),
        ("Moon", "moon.stars"),
        ("Bolt", "bolt"),
    ]
}

/// The avatar is redrawn whenever the sidebar updates, so a chosen picture is
/// decoded once and kept.
@MainActor
private final class AvatarImageCache {
    static let shared = AvatarImageCache()
    private var images: [String: NSImage] = [:]

    func image(at path: String) -> NSImage? {
        if let image = images[path] { return image }
        guard let image = NSImage(contentsOfFile: path) else { return nil }
        images[path] = image
        return image
    }
}

/// A round avatar drawn from the account settings. Falls back to a monogram when
/// no picture is chosen and no symbol is picked.
struct AccountAvatar: View {
    var size: CGFloat = 24
    @AppStorage("accountDisplayName") private var displayName = AccountProfile.defaultName
    @AppStorage("accountAvatarHex") private var hex = AccountProfile.colors[0]
    @AppStorage("accountAvatarImage") private var imagePath = ""
    @AppStorage("accountAvatarSymbol") private var symbol = ""

    private var monogram: String {
        String(displayName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1)).uppercased()
    }

    private var image: NSImage? {
        guard !imagePath.isEmpty else { return nil }
        return AvatarImageCache.shared.image(at: imagePath)
    }

    var body: some View {
        ZStack {
            Circle().fill(
                LinearGradient(
                    colors: [Color(hex: UInt32(hex)).opacity(0.72), Color(hex: UInt32(hex))],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
            )
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else if !symbol.isEmpty {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.44, weight: .semibold))
                    .foregroundStyle(Theme.onAccent)
            } else {
                Text(monogram.isEmpty ? "?" : monogram)
                    .font(.system(size: size * 0.42, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.onAccent)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Theme.accent.opacity(0.35), lineWidth: 1))
        .accessibilityHidden(true)
    }
}

/// The plan line. A developer build has no consumer subscription, so the plan reads
/// DEVELOPER and the lettering carries a slow sheen.
struct DeveloperBadge: View {
    var size: CGFloat = 20
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
            let phase = context.date.timeIntervalSinceReferenceDate
            let angle = reduceMotion ? 0 : phase * 42
            Text("DEVELOPER")
                .font(.system(size: size, weight: .heavy, design: .monospaced))
                .tracking(size * 0.18)
                .foregroundStyle(
                    AngularGradient(
                        colors: [Theme.accentBright, Theme.ornament, Theme.secondary, Theme.accentBright],
                        center: .center,
                        startAngle: .degrees(angle),
                        endAngle: .degrees(angle + 360)
                    )
                )
                .shadow(color: Theme.accent.opacity(0.35), radius: 7)
        }
        .accessibilityLabel("Developer plan")
    }
}

/// Settings → Account: the picture, the name, and the plan this build runs on.
struct AccountPane: View {
    @AppStorage("accountDisplayName") private var displayName = AccountProfile.defaultName
    @AppStorage("accountAvatarHex") private var hex = AccountProfile.colors[0]
    @AppStorage("accountAvatarImage") private var imagePath = ""
    @AppStorage("accountAvatarSymbol") private var symbol = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Account")
                    .font(Theme.display)
                    .foregroundStyle(Theme.text)
                Text("Your name and picture on this Mac. Nothing here leaves the device.")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 540, alignment: .leading)
            }

            profileCard
            planCard
        }
        .frame(maxWidth: 620, alignment: .leading)
    }

    private var profileCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 16) {
                AccountAvatar(size: 66)
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Your name", text: $displayName)
                        .textFieldStyle(.plain)
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.text)
                        .frame(maxWidth: 280)
                    Text("Shown in the sidebar and beside your messages.")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
                Spacer(minLength: 8)
            }

            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: "Colour")
                HStack(spacing: 10) {
                    ForEach(AccountProfile.colors, id: \.self) { value in
                        Circle()
                            .fill(Color(hex: UInt32(value)))
                            .frame(width: 22, height: 22)
                            .overlay {
                                Circle().strokeBorder(Theme.text, lineWidth: hex == value ? 2 : 0)
                            }
                            .overlay {
                                if hex == value {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 8, weight: .bold))
                                        .foregroundStyle(Theme.onAccent)
                                }
                            }
                            .contentShape(Circle())
                            .onTapGesture { hex = value }
                            .accessibilityLabel("Avatar colour \(value)")
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: "Icon")
                HStack(spacing: 8) {
                    ForEach(AccountProfile.symbols, id: \.name) { option in
                        let selected = symbol == option.symbol
                        Button {
                            symbol = option.symbol
                        } label: {
                            Group {
                                if option.symbol.isEmpty {
                                    Image(systemName: "textformat")
                                        .font(.system(size: 13, weight: .semibold))
                                } else {
                                    Image(systemName: option.symbol)
                                        .font(.system(size: 13, weight: .medium))
                                }
                            }
                            .frame(width: 30, height: 28)
                            .foregroundStyle(selected ? Theme.onAccent : Theme.textSecondary)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(selected ? Theme.accent : Theme.chipFill)
                            )
                        }
                        .buttonStyle(.plain)
                        .help(option.name)
                        .accessibilityLabel(option.name)
                    }
                    Spacer(minLength: 0)
                }
            }

            HStack(spacing: 8) {
                Button("Choose picture…") { choosePicture() }
                    .buttonStyle(.mari(.secondary, size: .small))
                if !imagePath.isEmpty {
                    Button("Remove picture") { imagePath = "" }
                        .buttonStyle(.mari(.danger, size: .small))
                }
                if AvatarImageCache.shared.image(at: imagePath) != nil {
                    Text((imagePath as NSString).lastPathComponent)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelStyle()
    }

    private var planCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                SectionHeader(title: "Plan")
                Spacer()
                DeveloperBadge(size: 18)
            }
            Text("This build is unrestricted and carries no consumer subscription. When Mari ships, Plus, Pro and Ultra will appear here.")
                .font(Theme.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                planChip("Plus", note: "Everyday use")
                planChip("Pro", note: "Heavier limits")
                planChip("Ultra", note: "Everything")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelStyle()
    }

    private func planChip(_ title: String, note: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(Theme.bodySmall.weight(.semibold))
                .foregroundStyle(Theme.textSecondary)
            Text(note)
                .font(Theme.caption)
                .foregroundStyle(Theme.textTertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Theme.glassFill, in: Theme.cardShape)
        .overlay(Theme.cardShape.strokeBorder(Theme.hairline, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    private func choosePicture() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a picture for your avatar."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        imagePath = url.path
    }
}