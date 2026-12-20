import SwiftUI

extension Color {
    static let rayBackground = Color(red:0.059,green:0.078,blue:0.106)
    static let rayCard = Color(red:0.114,green:0.141,blue:0.180)
    static let rayInset = Color(red:0.165,green:0.196,blue:0.239)
    static let rayAction = Color(red:0.545,green:0.835,blue:1)
    static let rayInk = Color(red:0.024,green:0.102,blue:0.165)
    static let rayStop = Color(red:0.79,green:0.145,blue:0.20)
    static let rayStroke = Color(red:0.57,green:0.70,blue:0.84)
    static let rayAccent = Color(red:0.725,green:0.851,blue:0.910)
    static let rayWarm = Color(red:0.975,green:0.736,blue:0.498)
}

extension View {
    func rayPanel(_ radius: CGFloat = 22) -> some View {
        glassEffect(.regular.tint(Color.rayCard.opacity(0.74)),in:.rect(cornerRadius:radius))
    }

    func rayPrimary() -> some View {
        buttonStyle(.glassProminent).tint(Color.rayAction)
    }

    func raySecondary() -> some View {
        buttonStyle(.glass).tint(Color.rayAccent)
            .overlay { Capsule().strokeBorder(Color.rayStroke.opacity(0.50),lineWidth:1).allowsHitTesting(false) }
    }
}
