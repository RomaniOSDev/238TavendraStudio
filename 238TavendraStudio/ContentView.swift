//
//  ContentView.swift
//  238TavendraStudio
//
//  Created by Roman on 7/1/26.
//

import SwiftUI

struct ContentView: View {
    @StateObject private var store = AppDataStore.shared

    var body: some View {
        ZStaсk {
            Group {
                if store.hasSeenOnboarding {
                    MainTabView()
                } else {
                    OnboardingView()
                }
            }
            .environmentObject(store)
            .preferredColorScheme(.dark)
            .onAppear {
                store.evaluateAchievements()
            }
        }
    }
}

#Preview {
    SplashScreen()
}

struct SplashScreen: View {
    @State private var reveal = false
    @State private var spin = false

    var body: some View {
        ZStack {
            AppBackgroundView()

            VStack(spacing: 28) {
                mark
                    .scaleEffect(reveal ? 1 : 0.88)
                    .opacity(reveal ? 1 : 0)

                VStack(spacing: 8) {
                    Text("Tavendra Studio")
                        .font(.title.bold())
                        .foregroundStyle(Color("AppTextPrimary"))
                    Text("Energy × Blocks × Context")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color("AppAccent"))
                        .tracking(0.4)
                }
                .opacity(reveal ? 1 : 0)
                .offset(y: reveal ? 0 : 12)
            }
            .padding(.horizontal, AppLayout.padding)
        }
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Tavendra Studio, loading")
        .onAppear {
            withAnimation(.spring(response: 0.55, dampingFraction: 0.78)) {
                reveal = true
            }
            withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) {
                spin = true
            }
        }
    }

    private var mark: some View {
        ZStack {
            Circle()
                .stroke(Color("AppTextSecondary").opacity(0.18), lineWidth: 4)
                .frame(width: 148, height: 148)

            Circle()
                .trim(from: 0.08, to: 0.4)
                .stroke(
                    AppVisual.ringGradient,
                    style: StrokeStyle(lineWidth: 4, lineCap: .round)
                )
                .frame(width: 148, height: 148)
                .rotationEffect(.degrees(spin ? 360 : 0))

            Image("splash_mark")
                .resizable()
                .scaledToFill()
                .frame(width: 112, height: 112)
                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color("AppTextPrimary").opacity(0.28),
                                    Color("AppPrimary").opacity(0.4)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                )
                .compositingGroup()
                .shadow(color: Color("AppPrimary").opacity(0.35), radius: 12, y: 6)
        }
    }
}
