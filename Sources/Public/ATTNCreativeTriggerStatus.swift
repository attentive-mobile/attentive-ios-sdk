//
//  ATTNCreativeTriggerStatus.swift
//  attentive-ios-sdk-framework
//
//  Created by Vladimir - Work on 2024-06-03.
//

import Foundation

@objc public class ATTNCreativeTriggerStatus: NSObject {
    /// Status passed to `ATTNCreativeTriggerCompletionHandler` when the creative is opened successfully
    @objc public static let opened = "CREATIVE_TRIGGER_STATUS_OPENED"
    /// Status passed to `ATTNCreativeTriggerCompletionHandler` when the creative is closed sucessfully
    @objc public static let closed = "CREATIVE_TRIGGER_STATUS_CLOSED"
    /** Status passed to the`ATTNCreativeTriggerCompletionHandler` when the Creative has been triggered but it is not
     opened successfully. This can happen if there is no available mobile app creative, if the creative
     is fatigued, if the creative call has been timed out, or if an unknown exception occurs.
    */
    @objc public static let notOpened = "CREATIVE_TRIGGER_STATUS_NOT_OPENED"
    /// Status passed to the `ATTNCreativeTriggerCompletionHandler` when the Creative is not closed due to an unknown exception
    @objc public static let notClosed = "CREATIVE_TRIGGER_STATUS_NOT_CLOSED"
    /** Status passed to the `ATTNCreativeTriggerCompletionHandler` when the user taps the creative's
     call-to-action and the SDK is about to open the Messages app. Reported at most once per
     creative launch, before Messages opens and before `closed`. A `closed` without it means the
     creative was dismissed without the CTA opening Messages. After a CTA tap the host app is
     usually in the background, so `closed` may arrive late, or not at all if the app is killed.
     */
    @objc public static let ctaOpenedMessages = "CREATIVE_TRIGGER_STATUS_CTA_OPENED_MESSAGES"
}
