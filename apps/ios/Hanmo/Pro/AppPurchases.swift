// AppPurchases.swift — reports verified StoreKit purchases to an independent
// application platform. Optional webhook integration can notify the owner.
// The platform verifies the App Store signature on each transaction;
// this file never states a price.
//
// Copy this file into the app target unchanged except for
// `PurchaseConfig.endpoint` and `PurchaseConfig.appKey`. Requires no packages, no Info.plist entries, and
// no account: the public App Key authorizes ingestion only.
//
// Optional AirTraffic attribution: if the app also uses AirTraffic (PostHogSDK),
// set `PurchaseReporter.distinctIdProvider = { PostHogSDK.shared.getDistinctId() }`
// at launch so every verified purchase automatically links to the buyer's
// pre- and post-purchase behavior timeline (works in both anonymous and
// identified modes; never pass PII such as email or phone number).
//
// Usage — two lines:
//   PurchaseReporter.start()                 // at launch: Transaction.updates
//   PurchaseReporter.report(verification)    // after product.purchase() succeeds
//
// Reporting the same transaction twice is expected; the backend keeps one row.

import Foundation
import os
import StoreKit
import UIKit

enum PurchaseConfig {
    /// The `purchaseEndpoint` and public `key` returned by `workers app-key`.
    static let endpoint = URL(string: "https://apps.air.build/v1/ingest/purchases")!
    static let appKey = "ak_production_7pL8_Q6lqCq_-H7Vil9MXtE7uNfR601UY0UEAwmKtEY"
}

struct PurchaseAttributionContext: Sendable {
    var source: String?
    var entrySource: String?
    var limit: String?
    var checkoutId: String?
    var platform: String?
    var releaseLabel: String?

    var dictionary: [String: String] {
        var out: [String: String] = [:]
        func put(_ key: String, _ value: String?) {
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return }
            out[key] = trimmed
        }
        put("source", source)
        put("entrySource", entrySource)
        put("limit", limit)
        put("checkoutId", checkoutId)
        put("platform", platform)
        put("releaseLabel", releaseLabel)
        return out
    }
}

enum PurchaseReporter {
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "app", category: "AppPurchases")
    @MainActor private static var listener: Task<Void, Never>?
    /// Transaction IDs already dispatched in this process so a concurrent
    /// `Transaction.updates` delivery does not race `product.purchase()`.
    @MainActor private static var reportedIDs: Set<UInt64> = []
    /// Optional provider returning the current AirTraffic distinct_id (e.g. `PostHogSDK.shared.getDistinctId()`).
    @MainActor static var distinctIdProvider: (() -> String?)?

    /// Listens for transactions that arrive outside the purchase flow
    /// (completed while the app was away, renewals, Ask to Buy). Call once
    /// at launch; a second call is ignored. Does not finish transactions —
    /// that stays with the app.
    @MainActor
    static func start() {
        guard listener == nil else { return }
        listener = Task.detached {
            for await result in Transaction.updates {
                report(result)
            }
        }
    }

    /// Call right after a successful `product.purchase()`, before finishing.
    /// Only StoreKit-verified results are sent; anything else would be
    /// refused by the backend anyway.
    static func report(
        _ result: VerificationResult<Transaction>,
        distinctId: String? = nil,
        attribution: PurchaseAttributionContext? = nil
    ) {
        guard case .verified(let transaction) = result else { return }
        Task {
            await send(
                result.jwsRepresentation,
                transactionID: transaction.id,
                distinctId: distinctId,
                attribution: attribution
            )
        }
    }

    /// One POST, one log line, no retry: a report that fails is a sale
    /// missing from the owner's feed, nothing else.
    @MainActor
    private static func send(
        _ jws: String,
        transactionID: UInt64,
        distinctId: String?,
        attribution: PurchaseAttributionContext?
    ) async {
        guard reportedIDs.insert(transactionID).inserted else { return }
        let id = String(transactionID)
        let info = Bundle.main.infoDictionary ?? [:]
        var body: [String: Any] = [
            "signedTransaction": jws,
            "appVersion": info["CFBundleShortVersionString"] as? String ?? "",
            "appBuild": info["CFBundleVersion"] as? String ?? "",
            "osVersion": "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
            "deviceModel": UIDevice.current.model,
        ]
        if let resolvedId = (distinctId ?? distinctIdProvider?())?.trimmingCharacters(in: .whitespacesAndNewlines),
           !resolvedId.isEmpty {
            body["distinctId"] = resolvedId
        }
        if let attr = attribution?.dictionary, !attr.isEmpty {
            body["attribution"] = attr
        }
        var request = URLRequest(url: PurchaseConfig.endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(PurchaseConfig.appKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 30
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let answer = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])
            let detail = answer?["status"] as? String ?? answer?["code"] as? String ?? ""
            log.notice("AppPurchases: reported \(id, privacy: .public) → \(status, privacy: .public) \(detail, privacy: .public)")
        } catch {
            log.notice("AppPurchases: reported \(id, privacy: .public) → error \(String(describing: error), privacy: .public)")
        }
    }
}
