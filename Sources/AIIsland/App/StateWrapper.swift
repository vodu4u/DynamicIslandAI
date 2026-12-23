import SwiftUI

/// `@State`, the property wrapper it always was. In the macOS 27 SDK `@State` is a macro whose plugin comes only with
/// the full Xcode, not with the Command Line Tools this app is built with. The wrapper itself is still there, under
/// this name; it's the same with older SDKs.
typealias ViewState<Value> = SwiftUI.State<Value>
