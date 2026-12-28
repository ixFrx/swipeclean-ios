import Photos
import SwiftUI

/// Clean dark-mode permission gate for `.notDetermined`, `.denied`, and `.restricted` states.
struct PermissionView: View {
    let status: PHAuthorizationStatus
    let onRequestAccess: () -> Void
    let onOpenSettings: () -> Void

    private var isDeniedOrRestricted: Bool {
        status == .denied || status == .restricted
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 28) {
                Spacer()

                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.22, green: 0.56, blue: 1.0).opacity(0.24),
                                    Color(red: 0.20, green: 0.86, blue: 0.48).opacity(0.14)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 96, height: 96)

                    Image(systemName: isDeniedOrRestricted ? "photo.badge.exclamationmark" : "photo.stack.fill")
                        .font(.system(size: 40, weight: .semibold))
                        .foregroundStyle(.white)
                }

                VStack(spacing: 10) {
                    Text(isDeniedOrRestricted ? "Photo Access Required" : "Clean Your Library Fast")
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
                        icon: "hand.draw.fill",
                        text: "Swipe left to queue trash, right to keep"
                    )
                    featureRow(
                        icon: "trash.slash.fill",
                        text: "Nothing is deleted until you review & confirm"
                    )
                    featureRow(
                        icon: "lock.shield.fill",
                        text: "100% on-device — your photos never leave iPhone"
                    )
                }
                .padding(18)
                .background(Color(red: 0.09, green: 0.09, blue: 0.11), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                )

                Spacer()

                VStack(spacing: 12) {
                    if status == .restricted {
                        Text("Photo Library access is restricted by Screen Time or device management.")
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.58))
                            .multilineTextAlignment(.center)
                    } else if status == .denied {
                        Button(action: onOpenSettings) {
                            Label("Open iOS Settings", systemImage: "gear")
                                .font(.headline)
                                .foregroundStyle(.black)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 16)
                                .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button(action: onRequestAccess) {
                            Text("Allow Photo Library Access")
                                .font(.headline)
                                .foregroundStyle(.black)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 16)
                                .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 28)
        }
    }

    private var descriptionText: String {
        switch status {
        case .denied:
            return "SwipeClean needs Read & Write access to your Photo Library to display your media and batch-delete queued items. Enable Photo access in Settings."
        case .restricted:
            return "Access to the Photo Library is currently restricted on this device."
        default:
            return "Grant Photo Library access to browse your photos, videos, and screenshots at full clarity and declutter effortlessly."
        }
    }

    private func featureRow(icon: String, text: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color(red: 0.35, green: 0.62, blue: 1.0))
                .frame(width: 24)
            Text(text)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.white.opacity(0.84))
            Spacer()
        }
    }
}
