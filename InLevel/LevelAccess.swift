import StoreKit
import SwiftUI

@MainActor
final class LevelAccess: ObservableObject {
    static let trialID = "au.h-v.in.level.trial"
    static let fullID = "au.h-v.in.level.full"

    @Published private(set) var status: LevelAccessStatus = .checking
    @Published private(set) var trialProduct: Product?
    @Published private(set) var fullProduct: Product?
    @Published private(set) var isBusy = false
    @Published private(set) var isLoadingProducts = false
    @Published private(set) var catalogMessage: String?
    @Published private(set) var message: String?

    private var refreshGeneration = 0
    private var latestObservedDate = Date.distantPast

    private var observedNow: Date {
        latestObservedDate = max(latestObservedDate, Date())
        return latestObservedDate
    }

    func observePurchases() async {
        for await result in Transaction.updates {
            guard case .verified(let transaction) = result,
                  transaction.productType == .nonConsumable,
                  [Self.trialID, Self.fullID].contains(transaction.productID)
            else { continue }
            await refresh()
            await transaction.finish()
        }
    }

    func refresh() async {
        refreshGeneration += 1
        let generation = refreshGeneration
        var hasFullAccess = false
        var trialStart: Date?
        var signedTrialDate = Date.distantPast
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result,
                  transaction.productType == .nonConsumable,
                  transaction.revocationDate == nil else { continue }
            switch transaction.productID {
            case Self.fullID:
                hasFullAccess = true
            case Self.trialID:
                // The restored transaction retains the original start date.
                trialStart = min(trialStart ?? .distantFuture, transaction.originalPurchaseDate)
                signedTrialDate = max(signedTrialDate, transaction.signedDate)
            default:
                break
            }
        }

        var appVerified = false
        var originalPaidPurchase = false
        if !hasFullAccess, let result = try? await AppTransaction.shared,
           case .verified(let app) = result {
            appVerified = true
            originalPaidPurchase = app.environment == .production &&
                LevelAccessStatus.isLegacyPurchase(originalBuild: app.originalAppVersion)
        }

        guard generation == refreshGeneration, !Task.isCancelled else { return }
        latestObservedDate = max(latestObservedDate, signedTrialDate)
        status = LevelAccessStatus.resolve(
            hasFullAccess: hasFullAccess,
            originalPaidPurchase: originalPaidPurchase,
            trialStart: trialStart,
            appVerified: appVerified,
            now: observedNow
        )
    }

    func monitorExpiration(for status: LevelAccessStatus) async {
        guard case .trial(let expiration) = status else { return }
        while !Task.isCancelled {
            let remaining = expiration.timeIntervalSince(observedNow)
            if remaining <= 0 {
                if self.status == status { self.status = .expired }
                return
            }
            do {
                try await Task.sleep(for: .seconds(min(remaining, 15)))
            } catch {
                return
            }
        }
    }

    func loadProducts() async {
        guard !isLoadingProducts else { return }
        isLoadingProducts = true
        catalogMessage = nil
        defer { isLoadingProducts = false }

        do {
            let products = try await Product.products(for: [Self.trialID, Self.fullID])
            trialProduct = products.first { $0.id == Self.trialID && $0.type == .nonConsumable && $0.price == .zero }
            fullProduct = products.first { $0.id == Self.fullID && $0.type == .nonConsumable }

            if fullProduct == nil {
                catalogMessage = "The App Store hasn’t made Full Access available. Retry App Store to check again."
            } else if trialProduct == nil {
                catalogMessage = "The App Store hasn’t made the free trial available. You can still purchase full access."
            }
        } catch {
            guard !Task.isCancelled else { return }
            catalogMessage = "The App Store prices couldn’t be loaded. Please try again."
        }
    }

    func retry() async {
        guard !isBusy else { return }
        isBusy = true
        message = nil
        defer { isBusy = false }
        async let pricing: Void = loadProducts()
        await refresh()
        await pricing
    }

    func purchaseFullAccess() async {
        guard !isBusy else { return }
        if status == .unavailable || fullProduct == nil {
            await retry()
        }
        guard status == .ready || status == .expired else {
            if status == .unavailable {
                message = "Your App Store access couldn’t be verified. Try Restore Purchase or Retry App Store."
            }
            return
        }
        guard let fullProduct else { return }
        await purchase(fullProduct)
    }

    func purchase(_ product: Product) async {
        guard !isBusy, status == .ready || status == .expired else { return }
        if product.id == Self.trialID {
            guard status == .ready, product.price == .zero, fullProduct != nil else { return }
        } else {
            guard product.id == Self.fullID else { return }
        }

        isBusy = true
        message = nil
        defer { isBusy = false }
        do {
            switch try await product.purchase() {
            case .success(let result):
                guard case .verified(let transaction) = result,
                      transaction.productID == product.id,
                      transaction.productType == .nonConsumable else {
                    message = "The App Store purchase could not be verified."
                    return
                }
                await refresh()
                await transaction.finish()
            case .pending:
                message = "Waiting for App Store purchase approval."
            case .userCancelled:
                break
            @unknown default:
                message = "The App Store hasn’t confirmed the purchase yet."
            }
        } catch {
            message = "The purchase could not be completed. Please try again."
        }
    }

    func restore() async {
        guard !isBusy else { return }
        isBusy = true
        message = nil
        defer { isBusy = false }
        do {
            try await AppStore.sync()
            await refresh()
            if status == .unavailable {
                _ = try? await AppTransaction.refresh()
                await refresh()
            }
            switch status {
            case .ready:
                message = "No previous In.Level purchase or trial was found for this App Store account."
            case .expired:
                message = "Your trial was restored and has already ended."
            case .unavailable:
                message = "In.Level access couldn’t be verified. Check your App Store connection and try again."
            default:
                break
            }
        } catch {
            message = "The App Store could not restore purchases. Please try again."
        }
    }
}

struct LevelPurchaseView: View {
    @ObservedObject var access: LevelAccess

    var body: some View {
        ZStack {
            InTheme.background.ignoresSafeArea()
            if access.status == .checking {
                ProgressView("Checking App Store access…")
            } else {
                ScrollView {
                    VStack(spacing: 16) {
                        BrandLogo()
                        details
                        actions
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
                    .padding(24)
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    @ViewBuilder
    private var details: some View {
        switch access.status {
        case .expired:
            Text("Your 14-day trial has ended").font(.title2.bold())
            Text("Unlock Level, Slope and Match to continue using In.Level.")
        case .unavailable:
            Text("App Store access is unavailable").font(.title2.bold())
            Text("Connect to the App Store to check your access or restore a previous purchase.")
        default:
            Text("Try In.Level free for 14 days").font(.title2.bold())
            Text("Use Level, Slope and Match during your trial. Access to these tools ends after 14 days.")
        }
    }

    private var actions: some View {
        VStack(spacing: 14) {
            if let full = access.fullProduct {
                Text("Full access is a one-time purchase of \(full.displayPrice). The trial never charges automatically.")
                    .foregroundStyle(.secondary)
            }
            if access.status == .ready {
                Button("Start 14-day Trial") {
                    guard let trial = access.trialProduct else { return }
                    Task { await access.purchase(trial) }
                }
                .buttonStyle(.borderedProminent)
                .tint(PaletteChoice.yellowGreen.left)
                .foregroundStyle(.black)
                .disabled(access.trialProduct == nil || access.fullProduct == nil)
            }
            Button("Purchase App") { Task { await access.purchaseFullAccess() } }
                .buttonStyle(.bordered)
                .disabled(access.isLoadingProducts && access.fullProduct == nil)
            Button("Restore Purchase") { Task { await access.restore() } }
            Button("Retry App Store") { Task { await access.retry() } }
            if access.isBusy || access.isLoadingProducts { ProgressView() }
            if let message = access.message {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
            if let catalogMessage = access.catalogMessage,
               access.fullProduct == nil || access.status == .ready {
                Text(catalogMessage).font(.footnote).foregroundStyle(.secondary)
            }
            Text(buildLabel)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .disabled(access.isBusy)
    }

    private var buildLabel: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "Version \(version) · Build \(build)"
    }
}
