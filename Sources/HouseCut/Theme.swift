import SwiftUI
import HouseCutKit

enum Theme {
    static let tint = Color(hex: 0xCCADC7), base = Color(hex: 0xB361A6), tone = Color(hex: 0x9C7797), shade = Color(hex: 0x77376D)
    static let ground = Color(hex: 0x141014), panel = Color(hex: 0x1D181D), raised = Color(hex: 0x2A232A), line = Color(hex: 0x3A313A), text = Color(hex: 0xEFE8EE), soft = Color(hex: 0xB5A8B3), warn = Color(hex: 0xF0B35A)
}
extension Color { init(hex: Int) { self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255) } }
extension NSColor { convenience init(hex: Int, _ a: CGFloat = 1) { self.init(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a) } }

struct Soft: ButtonStyle { var on = false, wide = false
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 12, weight: .medium)).lineLimit(1).fixedSize(horizontal: !wide, vertical: false).padding(.horizontal, 10).padding(.vertical, 5).frame(maxWidth: wide ? .infinity : nil).foregroundStyle(on ? .white : Theme.text)
            .background(on ? Theme.shade : Theme.raised, in: .rect(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(on ? Theme.base : Theme.line)).opacity(enabled ? c.isPressed ? 0.7 : 1 : 0.4).contentShape(.rect)
    }
}
struct IconButton: View { let icon: String, help: String; var on = false, size = 13.0; let act: () -> Void
    @Environment(\.isEnabled) var enabled
    var body: some View { Button(action: act) { Image(systemName: icon).font(.system(size: size)).frame(width: 26, height: 24).foregroundStyle(on ? Theme.tint : Theme.soft).background(on ? Theme.shade.opacity(0.7) : .clear, in: .rect(cornerRadius: 5)).contentShape(.rect) }.buttonStyle(.plain).help(help).accessibilityLabel(help).opacity(enabled ? 1 : 0.4) }
}
/// A labelled slider with a number you can type into. Double-click the label to reset.
struct Dial: View { let name: String; @Binding var value: Double; var range = -1.0...1.0, reset = 0.0, scale = 100.0, unit = "", digits = 0; var done: () -> Void = {}
    @State private var typing = ""; @FocusState private var focus: Bool
    private var shown: String { String(format: "%.\(digits)f", value * scale) + unit }
    var body: some View { HStack(spacing: 8) {
        Text(name).font(.system(size: 11.5)).foregroundStyle(Theme.soft).frame(width: 84, alignment: .leading).onTapGesture(count: 2) { value = reset; done() }.help("Double-click to reset")
        Slider(value: $value, in: range) { if !$0 { done() } }.controlSize(.mini).tint(Theme.base).accessibilityLabel(name)
        TextField("", text: $typing).textFieldStyle(.plain).font(.system(size: 11.5).monospacedDigit()).multilineTextAlignment(.trailing).frame(width: 48).focused($focus).foregroundStyle(Theme.text).accessibilityLabel("\(name) value")
            .onSubmit { commit() }.onChange(of: focus) { if !focus { commit() } }.onChange(of: value, initial: true) { if !focus { typing = shown } }
    } }
    private func commit() { let n = typing.filter { "0123456789.-".contains($0) }; if let v = Double(n), typing != shown { value = min(max(v / scale, range.lowerBound), range.upperBound); done() }; typing = shown }
}
struct Section_<C: View>: View { let title: String; @ViewBuilder let content: C
    var body: some View { VStack(alignment: .leading, spacing: 8) { Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text); content }.frame(maxWidth: .infinity, alignment: .leading).padding(12).overlay(alignment: .bottom) { Theme.line.frame(height: 1) } }
}
struct Hint: View { let icon: String, title: String, text: String
    var body: some View { VStack(spacing: 8) { Image(systemName: icon).font(.system(size: 26)).foregroundStyle(Theme.tone); Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text); Text(text).font(.system(size: 12)).foregroundStyle(Theme.soft).multilineTextAlignment(.center) }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity) }
}
