import StoreKit
import SwiftUI

@MainActor
final class LevelAccess: ObservableObject {
    @Published private(set) var status: LevelAccessStatus = .checking
    @Published private(set) var trialProduct: Product?
    @Published private(set) var fullProduct: Product?
    @Published private(set) var isBusy = false
    @Published private(set) var isLoadingProducts = false
    @Published private(set) var isChecking = false
    @Published private(set) var catalogMessage: String?
    @Published private(set) var message: String?

    var paymentsAllowed: Bool { AppStore.canMakePayments }

    private var accessTask: Task<Void, Never>?
    private var catalogTask: Task<Void, Never>?
    private var accessTimeout: Task<Void, Never>?
    private var catalogTimeout: Task<Void, Never>?
    private var latestObservedDate = Date.distantPast

    private var observedNow: Date {
        latestObservedDate = max(latestObservedDate, Date())
        return latestObservedDate
    }

    func becameActive() {
        // Apple authentication sheets also cause phase changes.
        guard !isBusy else { return }
        if !isChecking { checkAccess() }
        if !status.allowsMeasurements && !isLoadingProducts { loadProducts() }
    }

    func observePurchases() async {
        for await result in Transaction.updates {
            guard case .verified(let transaction) = result else { continue }
            await deliver(transaction)
        }
    }

    private func deliver(_ transaction: StoreKit.Transaction) async {
        guard let item = LevelProduct(rawValue: transaction.productID),
              transaction.productType == .nonConsumable else { return }

        let wasChecking = isChecking || status == .checking
        // A snapshot that began before this event must not overwrite the result.
        accessTask?.cancel()
        accessTimeout?.cancel()
        isChecking = false
        message = nil
        if transaction.revocationDate != nil {
            // Re-evaluate other rights (including an original paid download).
            if item == .full || status != .unlocked { status = .checking }
            checkAccess()
        } else {
            latestObservedDate = max(latestObservedDate, transaction.signedDate)
            status = status.delivering(item, originalDate: transaction.originalPurchaseDate, now: observedNow)
            // A replayed trial may arrive before a permanent entitlement on launch.
            if item == .trial && wasChecking && status != .unlocked {
                checkAccess(verifiedTrial: transaction.originalPurchaseDate)
            }
        }
        await transaction.finish()
    }

    // A slow StoreKit service must not leave the first launch spinner on screen
    // indefinitely. A replacement check cancels the previous writer, even when
    // an underlying StoreKit call is still waiting for a response.
    private func checkAccess(afterRestore: Bool = false, verifiedTrial: Date? = nil) {
        accessTask?.cancel()
        accessTimeout?.cancel()
        isChecking = true
        accessTimeout = Task {
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled else { return }
            if !status.allowsMeasurements { status = .unavailable }
            isChecking = false
            message = "Checking access is taking longer than usual. You can retry or restore your purchase."
        }
        accessTask = Task {
            guard !Task.isCancelled else { return }
            var trialStart = verifiedTrial
            var signedDate = Date.distantPast
            var unverified = false
            for await result in Transaction.currentEntitlements {
                guard !Task.isCancelled else { return }
                guard case .verified(let transaction) = result else {
                    unverified = true
                    continue
                }
                guard transaction.productType == .nonConsumable,
                      transaction.revocationDate == nil,
                      let item = LevelProduct(rawValue: transaction.productID) else { continue }
                if item == .full {
                    apply(.unlocked, afterRestore: afterRestore)
                    return
                }
                trialStart = min(trialStart ?? .distantFuture, transaction.originalPurchaseDate)
                signedDate = max(signedDate, transaction.signedDate)
            }
            guard !Task.isCancelled else { return }
            latestObservedDate = max(latestObservedDate, signedDate)

            // A verified active trial can be used even if the original app
            // receipt is slow. Still check for an older paid download.
            if let start = trialStart, start.addingTimeInterval(LevelAccessStatus.trialDuration) > observedNow,
               status != .unlocked {
                status = .trial(until: start.addingTimeInterval(LevelAccessStatus.trialDuration))
            }
            var receipt = try? await AppTransaction.shared
            guard !Task.isCancelled else { return }
            if afterRestore, isChecking, !status.allowsMeasurements, !Self.isVerified(receipt) {
                receipt = try? await AppTransaction.refresh()
            }
            guard !Task.isCancelled else { return }
            var legacy = false
            if case .verified(let app)? = receipt {
                legacy = app.environment == .production &&
                    LevelAccessStatus.isLegacyPurchase(originalBuild: app.originalAppVersion)
            }
            var resolved = LevelAccessStatus.resolve(
                hasFullAccess: false, originalPaidPurchase: legacy, trialStart: trialStart,
                appVerified: Self.isVerified(receipt), now: observedNow
            )
            if unverified && !resolved.allowsMeasurements { resolved = .unavailable }
            apply(resolved, afterRestore: afterRestore)
        }
    }

    private static func isVerified(_ result: VerificationResult<AppTransaction>?) -> Bool {
        if case .verified? = result { return true }
        return false
    }

    private func apply(_ result: LevelAccessStatus, afterRestore: Bool) {
        accessTimeout?.cancel()
        if !isChecking { message = nil }
        isChecking = false
        status = result
        if result.allowsMeasurements {
            message = nil
            return
        }
        if fullProduct == nil && !isLoadingProducts && catalogMessage == nil { loadProducts() }
        guard afterRestore else { return }
        switch result {
        case .ready:
            message = "No previous In.Level purchase or trial was found for this App Store account."
        case .expired:
            message = "Your trial was restored and has already ended."
        case .unavailable:
            message = "In.Level access couldn’t be verified. Check your App Store connection and try again."
        default:
            break
        }
    }

    func monitorExpiration(for status: LevelAccessStatus) async {
        guard case .trial(let expiration) = status else { return }
        while !Task.isCancelled {
            let remaining = expiration.timeIntervalSince(observedNow)
            if remaining <= 0 {
                if self.status == status {
                    self.status = .expired
                    loadProducts()
                }
                return
            }
            do {
                try await Task.sleep(for: .seconds(min(remaining, 15)))
            } catch {
                return
            }
        }
    }

    private func loadProducts() {
        catalogTask?.cancel()
        catalogTimeout?.cancel()
        isLoadingProducts = true
        catalogMessage = nil
        trialProduct = nil
        fullProduct = nil
        catalogTimeout = Task {
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled else { return }
            isLoadingProducts = false
            catalogMessage = "The App Store is taking longer than usual to return prices. Try again or restore a purchase."
        }
        catalogTask = Task {
            guard !Task.isCancelled else { return }
            do {
                let products = try await Product.products(for: LevelProduct.allCases.map(\.rawValue))
                guard !Task.isCancelled else { return }
                func valid(_ item: LevelProduct) -> Product? {
                    products.first {
                        $0.id == item.rawValue &&
                        item.accepts(price: $0.price, nonConsumable: $0.type == .nonConsumable)
                    }
                }
                trialProduct = valid(.trial)
                fullProduct = valid(.full)
                catalogMessage = nil
                if fullProduct == nil {
                    catalogMessage = "The App Store hasn’t returned a valid one-time price for In.Level. Retry App Store or restore an existing purchase."
                } else if trialProduct == nil {
                    catalogMessage = "The free trial is unavailable from the App Store. You can still buy full access."
                }
            } catch {
                guard !Task.isCancelled else { return }
                catalogMessage = "The App Store prices couldn’t be loaded. Check your connection and retry."
            }
            catalogTimeout?.cancel()
            isLoadingProducts = false
        }
    }

    func retry() {
        guard !isBusy else { return }
        message = nil
        checkAccess()
        loadProducts()
    }

    func purchase(_ item: LevelProduct) async {
        guard !isBusy, !isChecking else { return }
        guard status.canBuyFull else {
            if status == .unavailable { retry() }
            return
        }
        guard paymentsAllowed else {
            message = "In-app purchases are restricted on this device. Check Screen Time or device management settings."
            return
        }
        guard let fullProduct else {
            // Show the actual price before requesting payment, including after a retry.
            retry()
            return
        }
        let product: Product
        switch item {
        case .trial:
            guard status.offersTrial, let trialProduct else { return }
            product = trialProduct
        case .full:
            product = fullProduct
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
                    message = "The purchase couldn’t be verified. Use Restore Purchase to check your access."
                    checkAccess()
                    return
                }
                await deliver(transaction)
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
            checkAccess(afterRestore: true)
            if fullProduct == nil && !isLoadingProducts { loadProducts() }
        } catch {
            message = "The App Store couldn’t sync. Checking purchases already available on this device."
            checkAccess()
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
            if !access.paymentsAllowed {
                Text("In-app purchases are restricted on this device. Check Screen Time or device management settings.")
                    .font(.footnote)
            }
            if access.status.offersTrial {
                Button("Start 14-day Trial") {
                    Task { await access.purchase(.trial) }
                }
                .buttonStyle(.borderedProminent)
                .tint(PaletteChoice.yellowGreen.left)
                .foregroundStyle(.black)
                .disabled(!access.paymentsAllowed || access.isChecking || access.trialProduct == nil || access.fullProduct == nil)
            }
            Button("Purchase App") { Task { await access.purchase(.full) } }
                .buttonStyle(.bordered)
                .disabled(!access.paymentsAllowed || access.isChecking || access.isLoadingProducts)
            Button("Restore Purchase") { Task { await access.restore() } }
            Button("Retry App Store") { access.retry() }
            if access.isBusy || access.isChecking || access.isLoadingProducts {
                ProgressView()
                    .accessibilityLabel("Contacting the App Store")
            }
            if let message = access.message {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
            if access.paymentsAllowed, let catalogMessage = access.catalogMessage,
               access.fullProduct == nil || access.status.offersTrial {
                Text(catalogMessage).font(.footnote).foregroundStyle(.secondary)
                DisclosureGroup("App Store Details") {
                    VStack(alignment: .leading, spacing: 6) {
                        productDetail(.full, product: access.fullProduct)
                        if access.status.offersTrial { productDetail(.trial, product: access.trialProduct) }
                    }
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.footnote)
                .multilineTextAlignment(.leading)
            }
            Text(buildLabel)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .tint(PaletteChoice.yellowGreen.left)
        .disabled(access.isBusy)
    }

    private func productDetail(_ item: LevelProduct, product: Product?) -> some View {
        Text(item.rawValue + " · " + (product?.displayPrice ?? "Unavailable"))
    }

    private var buildLabel: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "Version \(version) · Build \(build)"
    }
}
