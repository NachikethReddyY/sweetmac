import FolderPeek
import Foundation

/// macOS starts the extension at NSExtensionMain, set by the linker, and finds this class by the
/// name in Info.plist. Nothing at the top level of this file ever runs.
@objc(FolderPeekPreviewController) final class FolderPeekPreviewController: PeekPreviewController {}
