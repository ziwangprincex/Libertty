import SwiftUI

/// SwiftUI's `State` as the property wrapper it is: from macOS 27's SDK `@State` is a macro
/// first, whose plugin only Xcode ships (not the Command Line Tools).
typealias ViewState<Value> = SwiftUI.State<Value>
