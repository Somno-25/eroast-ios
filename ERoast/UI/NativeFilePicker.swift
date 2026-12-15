import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
/// 系统的文件选择器，直接用 UIKit 的写法（与 BeanCard 相同）。
///
/// 不用 SwiftUI 的 `fileImporter`：它在真机上会把 Artisan 的 `.alog` 显示成灰色、选不了。
/// `[.item]` 放行全部文件类型；`asCopy: true` 让系统把选中的文件拷贝一份交给 app，
/// 不需要再申请访问权限。
struct NativeFilePicker: UIViewControllerRepresentable {
    var onPick: (Result<URL, Error>) -> Void
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (Result<URL, Error>) -> Void
        let onCancel: () -> Void

        init(onPick: @escaping (Result<URL, Error>) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let first = urls.first {
                onPick(.success(first))
            } else {
                onCancel()
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}
#elseif os(macOS)
/// macOS 兼容包装：呈现后立即弹出原生 `NSOpenPanel`，放行 `.alog` 等全部文件类型。
struct NativeFilePicker: View {
    var onPick: (Result<URL, Error>) -> Void
    var onCancel: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .onAppear {
                DispatchQueue.main.async {
                    Platform.pickAlogFile(onPick: onPick, onCancel: onCancel)
                }
            }
    }
}
#endif
