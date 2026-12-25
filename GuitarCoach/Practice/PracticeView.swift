import CoachingEngine
import SwiftUI

struct PracticeView: View {
    @State private var model = PracticeViewModel()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if model.canUseCamera {
                CameraPreview(session: model.camera.session) { model.camera.setOrientation($0) }
                    .overlay {
                        if let analysis = model.analysis {
                            FretboardOverlay(analysis: analysis, chord: model.currentChord)
                        }
                    }
                    .overlay { nutTapArea }
                    .ignoresSafeArea()
                    .overlay(alignment: .bottom) { controlsOverlay }
                    .overlay(alignment: .top) { guidanceOverlay }
            } else {
                permissionDeniedView
            }
        }
        .onAppear { model.start() }
        .onDisappear { model.stop() }
        .accessibilityElement(children: .contain)
    }

    private var guidanceOverlay: some View {
        VStack(spacing: 8) {
            Text(model.currentChord.name)
                .font(.system(.largeTitle, design: .rounded).bold())
                .foregroundStyle(.white)
                .shadow(radius: 4)

            Text(model.primaryMessage)
                .font(.system(.title3, design: .rounded))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .shadow(radius: 4)
                .accessibilityLabel("Coaching guidance: \(model.primaryMessage)")

            if model.allMessages.count > 1 {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(model.allMessages.dropFirst(), id: \.self) { message in
                        Text("• \(message)")
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                .accessibilityHidden(true)
            }
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(.black.opacity(0.35))
        // The nut may be behind this text; let taps through.
        .allowsHitTesting(false)
    }

    /// Covers the camera picture and turns a tap into a point on it.
    private var nutTapArea: some View {
        GeometryReader { geometry in
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { location in
                    guard let analysis = model.analysis,
                          let fit = AspectFit(image: analysis.imageSize, view: geometry.size) else { return }
                    model.tapFretboard(at: fit.imagePoint(at: ImagePoint(x: location.x, y: location.y)))
                }
        }
        .accessibilityElement()
        .accessibilityLabel("Nut position")
        .accessibilityValue(model.areFretsNumbered ? "Set" : "Not set")
        .accessibilityHint("Moves the nut by one fret: up toward the body, down toward the headstock.")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: model.moveNut(by: 1)
            case .decrement: model.moveNut(by: -1)
            @unknown default: break
            }
        }
        .accessibilityHidden(model.analysis?.neck == nil)
    }

    private var controlsOverlay: some View {
        VStack(spacing: 12) {
            if model.isAwaitingNut || model.areFretsNumbered {
                Button(action: model.toggleAwaitingNut) {
                    Label(model.isAwaitingNut ? "Cancel" : "Wrong fret numbers?",
                          systemImage: model.isAwaitingNut ? "xmark" : "hand.tap")
                        .font(.subheadline)
                        .padding(.horizontal)
                        .padding(.vertical, 12)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                .accessibilityHint(model.isAwaitingNut
                    ? "Goes back to automatic fret numbers."
                    : "Lets you tap the nut to number the frets yourself.")
            }
            Button(action: model.cycleChord) {
                Label("Next chord", systemImage: "arrow.triangle.2.circlepath")
                    .font(.headline)
                    .padding()
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .accessibilityHint("Moves to the next chord in the starter path.")
        }
        .padding(.bottom, 32)
    }

    private var permissionDeniedView: some View {
        VStack(spacing: 16) {
            Image(systemName: "camera.fill")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text("Camera access is needed to show finger placement.")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text("Enable camera access in Settings. Frames are processed on-device and never stored.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
    }
}
