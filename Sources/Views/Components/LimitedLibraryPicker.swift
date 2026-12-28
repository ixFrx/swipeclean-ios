import Photos
import PhotosUI
import SwiftUI

/// SwiftUI bridge for `PHPhotoLibrary.shared().presentLimitedLibraryPicker(from:completionHandler:)`.
private struct LimitedLibraryPickerHost: UIViewControllerRepresentable {
    @Binding var isPresented: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view.backgroundColor = .clear
        return controller
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        guard isPresented, !context.coordinator.isPresenting else { return }
        context.coordinator.isPresenting = true

        DispatchQueue.main.async {
            PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: uiViewController) { _ in
                Task { @MainActor in
                    context.coordinator.isPresenting = false
                    isPresented = false
                }
            }
        }
    }

    final class Coordinator {
        var isPresenting = false
    }
}

extension View {
    /// Presents the native iOS Limited Photo Library Picker whenever `isPresented` becomes `true`.
    func limitedLibraryPicker(isPresented: Binding<Bool>) -> some View {
        overlay {
            if isPresented.wrappedValue {
                LimitedLibraryPickerHost(isPresented: isPresented)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// Subtle, non-intrusive banner shown when iOS Photo Library access is set to `.limited`.
struct LimitedAccessBanner: View {
    let onManageSelection: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "photo.badge.plus")
                .font(.body.weight(.semibold))
                .foregroundStyle(Color(red: 1.0, green: 0.76, blue: 0.28))

            VStack(alignment: .leading, spacing: 2) {
                Text("Limited Photo Access")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Text("Only selected items are visible to SwipeClean.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.68))
            }

            Spacer(minLength: 8)

            Button("Select More", action: onManageSelection)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color(red: 1.0, green: 0.76, blue: 0.28), in: Capsule())
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color(red: 0.11, green: 0.11, blue: 0.13), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color(red: 1.0, green: 0.76, blue: 0.28).opacity(0.32), lineWidth: 1)
        )
    }
}
