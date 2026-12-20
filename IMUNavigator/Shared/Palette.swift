import SwiftUI

extension Color {
    static let rayBackground = Color(red:0.059,green:0.078,blue:0.106)
    static let rayCard = Color(red:0.114,green:0.141,blue:0.180)
    static let rayInset = Color(red:0.165,green:0.196,blue:0.239)
    static let rayAction = Color(red:0.208,green:0.286,blue:0.345)
    static let rayInk = Color(red:0.834,green:0.917,blue:0.962)
    static let rayAccent = Color(red:0.725,green:0.851,blue:0.910)
    static let rayMuted = Color(red:0.662,green:0.702,blue:0.754)
    static let raySelection = Color(red:0.310,green:0.400,blue:0.470)
    static let rayStop = Color(red:1,green:0.707,blue:0.682)
    static let rayWarm = Color(red:0.940,green:0.781,blue:0.611)
}

extension View {
    func rayPanel(_ radius: CGFloat = 22) -> some View {
        background(Color.rayCard,in:.rect(cornerRadius:radius))
    }

    func rayPrimary() -> some View {
        buttonStyle(.glassProminent).tint(Color.rayAction)
    }

    func raySecondary() -> some View {
        buttonStyle(.glass).tint(Color.rayAccent)
    }
}
