import Engine
import SwiftUI

struct ViewerPane: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: model.selected?.name ?? "Viewer")
            Group {
                if let reason = model.selected?.reason {
                    Empty(text: reason, colour: Theme.error)
                } else {
                    Empty(text: "No clip chosen")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.viewer)
    }
}
