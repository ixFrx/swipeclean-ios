import Photos
import PhotosUI
import SwiftUI

// MARK: - Permission Gate

struct PermissionView: View {
    let status: PHAuthorizationStatus
    let onRequestAccess: () -> Void
    let onOpenSettings: () -> Void

    @EnvironmentObject private var languageManager: AppLanguageManager

    private var isDeniedOrRestricted: Bool {
        status == .denied || status == .restricted
    }

    var body: some View {
        let _ = languageManager.language
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 28) {
                HStack {
                    Spacer()
                    Button {
                        languageManager.toggleLanguage()
                    } label: {
                        Text(languageManager.language.quickSwitchPillLabel)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(OLEDTheme.elevatedSurface, in: Capsule())
                            .overlay(Capsule().strokeBorder(OLEDTheme.hairline, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(languageManager.language.quickSwitchAccessibilityLabel)
                }

                Spacer()

                SweepBotView(mood: .idle, size: 150)

                VStack(spacing: 10) {
                    Text(isDeniedOrRestricted
                        ? L10n.pick("Photo Access Required", ar: "مطلوب إذن الوصول للصور")
                        : L10n.pick("SwipeClean Command Center", ar: "مرحباً بك في SwipeClean"))
                        .font(.title2.bold())
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)

                    Text(descriptionText)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.68))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12)
                }

                VStack(spacing: 12) {
                    featureRow(
                        icon: "square.stack.3d.down.right.fill",
                        text: L10n.pick("Divide & Conquer giant libraries in safe waves", ar: "قسّم مكتبتك الكبيرة إلى دفعات آمنة وسهلة")
                    )
                    featureRow(
                        icon: "sparkles",
                        text: L10n.pick("Shrink 4K60, Screen Recordings & ProRAW on-device", ar: "اضغط فيديوهات 4K وتسجيلات الشاشة و ProRAW على جهازك")
                    )
                    featureRow(
                        icon: "lock.shield.fill",
                        text: L10n.pick("100% private — your media never leaves iPhone", ar: "خصوصية 100% — ملفاتك لا تغادر الآيفون أبداً")
                    )
                }
                .padding(18)
                .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))

                Spacer()

                VStack(spacing: 12) {
                    if status == .restricted {
                        Text(L10n.pick(
                            "Photo Library access is restricted by Screen Time or device management.",
                            ar: "الوصول إلى مكتبة الصور مقيّد عبر مدة استخدام الجهاز أو إدارة الجهاز."
                        ))
                            .font(.footnote).foregroundStyle(.white.opacity(0.58)).multilineTextAlignment(.center)
                    } else if status == .denied {
                        Button(action: onOpenSettings) {
                            Label(L10n.pick("Open iOS Settings", ar: "فتح إعدادات الآيفون"), systemImage: "gear")
                                .font(.headline).foregroundStyle(.black)
                                .frame(maxWidth: .infinity).padding(.vertical, 16)
                                .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button(action: onRequestAccess) {
                            Text(L10n.t("Allow Photo Library Access"))
                                .font(.headline).foregroundStyle(.black)
                                .frame(maxWidth: .infinity).padding(.vertical, 16)
                                .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 28)
        }
    }

    private var descriptionText: String {
        switch status {
        case .denied:
            return L10n.pick(
                "SwipeClean needs Read & Write access to inspect sizes, run hardware HEIC/HEVC compression, and batch-delete queued items.",
                ar: "يحتاج SwipeClean لصلاحية القراءة والكتابة لفحص الأحجام وضغط الصور والفيديوهات وحذف العناصر التي تختارها."
            )
        case .restricted:
            return L10n.pick(
                "Access to the Photo Library is currently restricted on this device.",
                ar: "الوصول لمكتبة الصور مقيّد حالياً على هذا الجهاز."
            )
        default:
            return L10n.pick(
                "Grant Photo Library access to unlock Universal Buckets, Divide & Conquer Waves, Media X-Ray, and 120Hz swiping.",
                ar: "امنح صلاحية الوصول للصور للاستفادة من المجلدات الذكية وضغط الدفعات وفحص الملفات والتنظيف السريع بالسحب."
            )
        }
    }

    private func featureRow(icon: String, text: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.subheadline.weight(.semibold)).foregroundStyle(OLEDTheme.cyanAccent).frame(width: 24)
            Text(text).font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.84))
            Spacer()
        }
    }
}

// MARK: - Limited Access Banner & Picker

private struct LimitedLibraryPickerHost: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIViewController(context: Context) -> UIViewController {
        let vc = UIViewController(); vc.view.backgroundColor = .clear; return vc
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
    final class Coordinator { var isPresenting = false }
}

extension View {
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

struct LimitedAccessBanner: View {
    let onManageSelection: () -> Void
    @EnvironmentObject private var languageManager: AppLanguageManager

    var body: some View {
        let _ = languageManager.language
        HStack(spacing: 12) {
            Image(systemName: "photo.badge.plus").font(.body.weight(.semibold)).foregroundStyle(OLEDTheme.amberAccent)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.t("Limited Photo Access")).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                Text(L10n.pick("Only selected items are visible to SwipeClean.", ar: "العناصر المحددة فقط هي الظاهرة في SwipeClean.")).font(.caption).foregroundStyle(.white.opacity(0.68))
            }
            Spacer(minLength: 8)
            Button(L10n.pick("Select More", ar: "اختر المزيد"), action: onManageSelection)
                .font(.caption.weight(.semibold)).foregroundStyle(.black)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(OLEDTheme.amberAccent, in: Capsule())
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(OLEDTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(OLEDTheme.amberAccent.opacity(0.32), lineWidth: 1))
    }
}

// MARK: - Floating Deletion Confirmation Banner

struct DeletionConfirmationBanner: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3.weight(.semibold))
                .foregroundStyle(OLEDTheme.emeraldAccent)
                .padding(.top, 1)

            Text(message)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 4)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.65))
                    .padding(6)
                    .background(Color.white.opacity(0.1), in: Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(red: 0.10, green: 0.11, blue: 0.12).opacity(0.95))
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        )
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(OLEDTheme.emeraldAccent.opacity(0.35), lineWidth: 1))
        .shadow(color: .black.opacity(0.55), radius: 18, y: 8)
    }
}
