import SwiftUI

struct DisplayMark: View {
    let extended: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 7).fill(.black)
            ZStack {
                LinearGradient(colors: [.indigo, .blue, .cyan], startPoint: .bottomLeading, endPoint: .topTrailing)
                Circle().fill(.white.opacity(0.16)).offset(x: 20, y: 16)
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .clipShape(.rect(cornerRadius: 5))
            .padding(3)
            .padding(.top, extended ? 0 : 7)
            RoundedRectangle(cornerRadius: 3).fill(.black).frame(width: 17, height: 8)
        }
        .animation(reduceMotion ? nil : .snappy, value: extended)
    }
}
