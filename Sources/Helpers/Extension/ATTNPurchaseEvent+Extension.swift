//
//  ATTNPurchaseEvent+Extension.swift
//  attentive-ios-sdk-framework
//
//  Created by Vladimir - Work on 2024-06-03.
//

import Foundation

extension ATTNPurchaseEvent: ATTNEventRequestProvider {
    var eventRequests: [ATTNEventRequest] {
        var eventRequests = [ATTNEventRequest]()

        guard !items.isEmpty else {
            Loggers.event.debug("No items found in the purchase event.")
            return []
        }

        for item in items {
            var metadata = [String: Any]()
            item.addItem(toDictionary: &metadata, with: priceFormatter)
            metadata["orderId"] = order.orderId

            if let cart = cart {
                metadata.addEntryIfNotNil(key: "cartId", value: cart.cartId)
                metadata.addEntryIfNotNil(key: "cartCoupon", value: cart.cartCoupon)
            }

            eventRequests.append(
                .init(
                    metadata: metadata,
                    eventNameAbbreviation: ATTNEventTypes.purchase
                )
            )
        }

        let cartTotalString = priceFormatter.string(from: computedTotal)
        for eventRequest in eventRequests {
            eventRequest.metadata["cartTotal"] = cartTotalString
        }

        var orderConfirmedMetadata = [String: Any]()
        orderConfirmedMetadata["orderId"] = order.orderId
        orderConfirmedMetadata["cartTotal"] = cartTotalString
        orderConfirmedMetadata["currency"] = items.first?.price.currency

        var products = [[String: Any]]()
        for item in items {
            var product = [String: Any]()
            item.addItem(toDictionary: &product, with: priceFormatter)
            products.append(product)
        }
        orderConfirmedMetadata["products"] = try? ATTNJsonUtils.convertObjectToJson(products) ?? "[]"
        eventRequests.append(
            .init(
                metadata: orderConfirmedMetadata,
                eventNameAbbreviation: ATTNEventTypes.orderConfirmed
            )
        )

        return eventRequests
    }
}

// MARK: Internal Helpers
extension ATTNPurchaseEvent {
    /// The SDK-computed purchase total: the sum of `price × quantity` over all items
    /// (MSDK-598). The legacy `/e` request and the v2 auto-conversion both read this,
    /// so the two endpoints always send the same total and flipping
    /// `isV2EndpointEnabled` doesn't change it.
    ///
    /// The arithmetic uses a handler that doesn't raise. With the default handler,
    /// arithmetic on a non-finite price (an unparseable price string yields
    /// `NSDecimalNumber.notANumber`) raises an Objective-C exception that Swift can't
    /// catch, which crashes the host app. This handler returns NaN instead.
    var computedTotal: NSDecimalNumber {
        let behavior = NSDecimalNumberHandler(
            roundingMode: .plain,
            scale: Int16(NSDecimalNoScale),
            raiseOnExactness: false,
            raiseOnOverflow: false,
            raiseOnUnderflow: false,
            raiseOnDivideByZero: false
        )
        return items.reduce(NSDecimalNumber.zero) { total, item in
            let lineTotal = item.price.amount.multiplying(by: NSDecimalNumber(value: item.quantity), withBehavior: behavior)
            return total.adding(lineTotal, withBehavior: behavior)
        }
    }
}
