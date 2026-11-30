//
//  ATTNSDK+Initializers.swift
//  attentive-ios-sdk-framework
//

import Foundation

// MARK: - Convenience initializers
extension ATTNSDK {
    /// Creates the SDK with the inbox on (see `inboxEnabled`).
    public convenience init(domain: String, mode: ATTNSDKMode, pushEnabled: Bool = true) {
        self.init(domain: domain, mode: mode, pushEnabled: pushEnabled, inboxEnabled: true)
    }

    /// Creates the SDK in production mode, with push and the inbox on.
    @objc(initWithDomain:)
    public convenience init(domain: String) {
        self.init(domain: domain, mode: .production)
    }

    /// Objective-C initializer. Pass `mode` as the raw value of `ATTNSDKMode`; unrecognized
    /// values default to production.
    @available(swift, deprecated: 0.6, message: "Please use init(domain:mode:pushEnabled:) instead.")
    @objc(initWithDomain:mode:)
    public convenience init(domain: String, mode: String) {
        self.init(domain: domain, mode: ATTNSDKMode(rawValue: mode) ?? .production)
    }

    /// Objective-C initializer with push-provider opt-out. Pass `mode` as the raw value
    /// of `ATTNSDKMode` ("debug" or "production"); unrecognized values default to production.
    @objc(initWithDomain:mode:pushEnabled:)
    public convenience init(domain: String, mode: String, pushEnabled: Bool) {
        self.init(domain: domain, mode: ATTNSDKMode(rawValue: mode) ?? .production, pushEnabled: pushEnabled)
    }

    /// Objective-C initializer with the push-provider opt-out and an explicit inbox setting (see
    /// `inboxEnabled`). Pass `mode` as the raw value of `ATTNSDKMode` ("debug" or "production");
    /// unrecognized values default to production.
    @objc(initWithDomain:mode:pushEnabled:inboxEnabled:)
    public convenience init(domain: String, mode: String, pushEnabled: Bool, inboxEnabled: Bool) {
        self.init(
            domain: domain,
            mode: ATTNSDKMode(rawValue: mode) ?? .production,
            pushEnabled: pushEnabled,
            inboxEnabled: inboxEnabled
        )
    }

    /// Async initializer that reports success/failure after background setup.
    public static func initialize(
        domain: String,
        mode: ATTNSDKMode = .production,
        pushEnabled: Bool = true,
        completion: @escaping (Result<ATTNSDK, Error>) -> Void) {
            initialize(domain: domain, mode: mode, pushEnabled: pushEnabled, inboxEnabled: true, completion: completion)
        }

    /// Async initializer with an explicit inbox setting (see `inboxEnabled`) that reports
    /// success/failure after background setup.
    public static func initialize(
        domain: String,
        mode: ATTNSDKMode = .production,
        pushEnabled: Bool = true,
        inboxEnabled: Bool,
        completion: @escaping (Result<ATTNSDK, Error>) -> Void) {
            if ATTNAPI.isInvalidDomain(domain) {
                Loggers.creative.error("ATTNSDK initialization failed - invalid domain: \(domain, privacy: .public)")
                DispatchQueue.main.async {
                    completion(.failure(ATTNError.invalidDomain))
                }
                return
            }
            let sdk = ATTNSDK(domain: domain, mode: mode, pushEnabled: pushEnabled, inboxEnabled: inboxEnabled)
            DispatchQueue.global(qos: .userInitiated).async {
                let setupSucceeded = sdk.webViewHandler != nil
                DispatchQueue.main.async {
                    if setupSucceeded {
                        Loggers.creative.debug("ATTNSDK async initialization successful - Visitor ID: \(sdk.userIdentity.visitorId, privacy: .public)")
                        completion(.success(sdk))
                    } else {
                        Loggers.creative.error("ATTNSDK async initialization failed - webViewHandler setup unsuccessful")
                        completion(.failure(ATTNError.initializationFailed))
                    }
                }
            }
        }
}
