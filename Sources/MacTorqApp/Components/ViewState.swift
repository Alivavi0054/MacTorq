import SwiftUI

/// Local state for a view, held with `@StateObject`.
///
/// MacTorq builds with the Command Line Tools toolchain, which cannot load SwiftUI's
/// `@State` macro plugin on current SDKs ("plugin for module 'SwiftUIMacros' not found").
/// `@StateObject` is a plain property wrapper, so views keep transient state in this box:
///
///     @StateObject private var search = ViewState("")
///     TextField("Search", text: $search.value)
final class ViewState<Value>: ObservableObject {
    @Published var value: Value

    init(_ value: Value) {
        self.value = value
    }
}
