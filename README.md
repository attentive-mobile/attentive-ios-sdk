# Attentive iOS SDK

The Attentive mobile SDK provides functionalities like gathering user identity, collecting event data, and rendering creatives for your app. This enables cross-platform journeys, enhanced reporting, and revenue attributions.

## Prerequisites

### iOS Version
We support iOS 15.0+ due to the benefits of Swift Concurrency only available on that version and higher.

### Cocoapods

> [!IMPORTANT]
> **CocoaPods will not receive new SDK versions after December 2, 2026.** On that date the CocoaPods trunk becomes [read-only](https://blog.cocoapods.org/CocoaPods-Specs-Repo/), so new releases of `ATTNSDKFramework` can no longer be published there. Apps already installing the SDK through CocoaPods keep working, but they won't get new fixes or features.
>
> **To keep receiving updates, switch to [Swift Package Manager](#swift-package-manager-recommended):**
>
> 1. Remove `pod 'ATTNSDKFramework'` from your Podfile and run `pod install` (or `pod deintegrate` if it was your only pod).
> 2. In Xcode, add the package `https://github.com/attentive-mobile/attentive-ios-sdk` to your app target.
> 3. Update your imports if needed:
>    - **Swift:** no changes. `import ATTNSDKFramework` works the same.
>    - **Objective-C:** replace the CocoaPods imports (`ATTNSDKFramework-Swift.h` and `ATTNSDKFramework-umbrella.h`) with `@import ATTNSDKFramework;`.
>
> If you can't move off CocoaPods yet, you can point your Podfile at a release tag in this repository instead of trunk:
>
> ```ruby
> pod 'ATTNSDKFramework', :git => 'https://github.com/attentive-mobile/attentive-ios-sdk.git', :tag => '2.2.1'
> ```
>
> If you integrate through the [Attentive React Native SDK](https://github.com/attentive-mobile/attentive-react-native-sdk), don't follow these steps. Guidance for React Native apps is coming in that repository.

The SDK is available through [CocoaPods](https://cocoapods.org) as `ATTNSDKFramework`. To install the SDK in a separate project using Cocoapods, include the pod in your application’s Podfile:

```ruby
target 'MyApp' do
  pod 'ATTNSDKFramework', '2.2.1'
end
```

And then make sure to run:

```ruby
pod install
```


### Swift Package Manager (Recommended)

We also support adding the dependency via Swift Package Manager. SPM resolves a pre-built universal `XCFramework` from the GitHub release and automatically handles embedding, code signing, and stripping of non-distributable content (e.g. headers and Swift module metadata) during archiving.

SPM: Manually select https://github.com/attentive-mobile/attentive-ios-sdk in Xcode package dependency UI.

### XCFramework (Manual Integration)

Universal `XCFramework` is supported for consumers on Xcode 26.6+.

A pre-built `ATTNSDKFramework.xcframework` is attached to each [GitHub release](https://github.com/attentive-mobile/attentive-ios-sdk/releases). If you cannot use SPM or CocoaPods, you can integrate it manually:

1. Download `ATTNSDKFramework.xcframework.zip` from the desired release and unzip it.
2. Drag the `ATTNSDKFramework.xcframework` folder into your Xcode project navigator.
3. Select your app target, go to **General > Frameworks, Libraries, and Embedded Content**.
4. Ensure `ATTNSDKFramework.xcframework` is listed and set to **"Embed & Sign"**.

> [!WARNING]
> **We strongly recommend using SPM or CocoaPods instead of manual XCFramework integration.** The XCFramework is a dynamic framework, and incorrect embedding can cause App Store submission failures. A common issue is Apple rejecting the archive with:
>
> *"Invalid Bundle. The bundle at 'YourApp.app/Frameworks/ATTNSDKFramework.framework' contains disallowed nested bundles."*
>
> This happens when the framework's `Headers/` and `Modules/` directories are not stripped during archiving. To avoid this, always add the XCFramework through the **General > Frameworks, Libraries, and Embedded Content** UI with **"Embed & Sign"** — do not manually add it via a Copy Files build phase. SPM avoids this entirely because it handles the embedding and stripping automatically.


## Usage

See the [Example Project](https://github.com/attentive-mobile/attentive-ios-sdk/tree/main/Example) for a sample of how the Attentive
iOS SDK is used.

See the [Bonni App](https://github.com/attentive-mobile/attentive-ios-sdk/tree/main/Bonni) for a sample of how the push integration works.

> [!IMPORTANT]
> Please refrain from using any internal or undocumented classes or methods as they may change between releases.

### Setup with an AI coding agent

If you use Claude Code, Cursor, Copilot, Codex, or another AI coding agent, you can have the agent walk you through setup. Point it at [`AGENTS.md`](./AGENTS.md) in this repo — it's a step-by-step integration guide written for agents that handles SPM/CocoaPods wiring, `AppDelegate` initialization, and an interactive push-setup flow (APNs entitlement detection, `UNUserNotificationCenterDelegate` hooks, optional Notification Service Extension, and deep-link routing).

**To trigger the flow**, open your project in your agent of choice and paste a prompt like:

> Integrate the Attentive iOS SDK into this app. Follow the guide at https://github.com/attentive-mobile/attentive-ios-sdk/blob/main/AGENTS.md top-to-bottom and ask me any questions it tells you to ask before writing code.

The agent will collect your Attentive domain, inspect the project (dependency manager, app lifecycle, deployment target), add the dependency, wire up `ATTNSDK.initialize` and `ATTNEventTracker.setup` in your `AppDelegate`, and then ask whether you want push notifications enabled before going further.

**What the agent flow intentionally does not do:**

- **`identify` / `clearUser` / `updateUser` wiring.** These hook into your login, logout, and account-switch flows, which are sensitive auth-adjacent code paths. You should decide where they go.
- **Event recording (`ATTNPurchaseEvent`, `ATTNAddToCartEvent`, `ATTNProductViewEvent`, `ATTNCustomEvent`).** Where and how you fire these is highly domain-specific (your checkout, cart, and PDP code is yours), so the agent leaves them to you.
- **Showing Creatives.** Creatives are optional functionality, so the agent doesn't wire them up by default.

For all of these, follow the relevant sections of this README.

### SDK Logging

In addition to the SDK’s standard logging (e.g., Xcode’s debug console), Attentive iOS SDK logs are also emitted to Apple’s unified logging system. To view them in Console.app, run your app on a simulator or device, open Console, and filter for **attentive-ios-sdk** to see all SDK log output.

## Step 1 - SDK initialization

### Initialize the SDK

**Note** the SDK must be initialized as soon as possible after application startup. This is required for us to properly track metrics and to ensure the SDK functions properly.

The code snippets and examples below assume you are working in Swift or Objective C. To make the SDK available, you need to import the header
file after installing the SDK:

#### Swift
```swift
import ATTNSDKFramework
```

```swift
// Initialize the SDK with your attentive domain, in production mode

  ATTNSDK.initialize(domain: "myCompanyDomain", mode: .production) { result in
    switch result {
    case .success(let sdk):
      self.attentiveSdk = sdk

      // Initialize the AttentiveEventTracker. The AttentiveEventTracker is used to send user events (e.g. a Purchase) to Attentive. It must be set up before it can be used to send events.
      ATTNEventTracker.setup(with: sdk)

    case .failure(let error):
      // Handle init failure
      print("Attentive SDK failed to initialize: \(error)")
    }
  }
```

#### Objective-C
```objective-c
// Swift Package Manager or XCFramework
@import ATTNSDKFramework;

// CocoaPods
#import "ATTNSDKFramework-Swift.h"
#import "ATTNSDKFramework-umbrella.h"
```

```objective-c

ATTNSDK *sdk = [[ATTNSDK alloc] initWithDomain:@"myCompanyDomain"];

ATTNSDK *sdk = [[ATTNSDK alloc] initWithDomain:@"myCompanyDomain" mode:@"debug"];

[ATTNEventTracker setupWithSdk:sdk];
```

### Opting out of push (for apps that don't use Attentive for push)

If another provider owns push on your app, pass `pushEnabled: false` at init. The SDK will then:

- **Not** request push permission, register with APNs, or store any push token.
- **Not** observe `UIApplication.didBecomeActiveNotification`, so `handleRegularOpen` is never fired automatically.
- Treat every push entry point (`registerForPushNotifications`, `registerDeviceToken`, `failedToRegisterForPush`, `handleRegularOpen`, `handleForegroundPush`, `handlePushOpen`) as a no-op if you call them.
- Turn off the [inbox](#inbox), which needs Attentive push. It shows as empty and makes no requests, whatever `inboxEnabled` is set to.
- Continue to support: `identify` and `clearUser`, events (Step 3), email/SMS subscriptions (Step 5), and creatives (Step 6).

> [!NOTE]
> **`updateUser` currently requires a push token.** `updateUser(email:phone:callback:)` will abort with `ATTNSDKError.missingPushToken` when no token is available, which will always be the case with `pushEnabled: false`. Use `clearUser()` followed by `identify(...)` to switch users on non-push installs until this is relaxed in a future SDK release.

Email/SMS opt-in and opt-out (Step 5) still work: with `pushEnabled: false`, requests are sent immediately without a push token (rather than queueing until one is available, which is the push-enabled behavior).

The default is `pushEnabled: true`; only set this to `false` if Attentive is not your push provider.

#### Swift
```swift
ATTNSDK.initialize(domain: "myCompanyDomain", mode: .production, pushEnabled: false) { result in
  switch result {
  case .success(let sdk):
    self.attentiveSdk = sdk
    ATTNEventTracker.setup(with: sdk)
  case .failure(let error):
    print("Attentive SDK failed to initialize: \(error)")
  }
}
```

#### Objective-C
```objective-c
ATTNSDK *sdk = [[ATTNSDK alloc] initWithDomain:@"myCompanyDomain" mode:@"production" pushEnabled:NO];
[ATTNEventTracker setupWithSdk:sdk];
```

When `pushEnabled` is `false`, you can skip **Step 4 - Integrate With Push** entirely; the calls in that section are no-ops in this mode.

## Step 2 - Identify the current user

When you gather information about the current user (user ID, email, phone, etc), you can pass it to Attentive for identification purposes via the `identify` function. You can call identify every time to add any additional information about the user.

Here is the list of possible identifiers available in `ATTNIdentifierType`:

| Identifier Name | Constant Name | Type | Description |
| ------------------ | ------------------ | ------------------------------------- | ----------------------------------------------------------------------------------------------------------------------- |
| Client User ID | `clientUserId` | `String` | Your unique identifier for the user. This should be consistent across the user's lifetime. For example, a database id. |
| Phone | `phone` | `String` | The users's phone number in E.164 format |
| Email | `email` | `String` | The users's email |
| Shopify ID | `shopifyId` | `String` | The users's Shopify ID |
| Klaviyo ID | `klaviyoId` | `String` | The users's Klaviyo ID |
| Custom Identifiers | `customIdentifiers` | `[String: String]` | Key-value pairs of custom identifier names and values. The values should be unique to this user. |

#### Swift
```swift
sdk.identify([
  ATTNIdentifierType.clientUserId : "myAppUserId",
  ATTNIdentifierType.phone : "+15556667777"
])
```

#### Objective-C
```objective-c
[sdk identify:@{
  ATTNIdentifierType.clientUserId: @"myAppUserId",
  ATTNIdentifierType.phone: @"+15556667777"
}];
```
### Clearing user data

If the user "logs out" of your application, you can call `clearUser` to remove all current identifiers.

#### Swift
```swift
sdk.clearUser()
```

#### Objective-C
```objective-c
[sdk clearUser];
```

> **Push token users:** If your app uses Attentive push notifications, `clearUser` will also detach the push token from the logged-out user on the server, so they no longer receive push notifications on this device. Make sure to call `clearUser()` on every logout path.

### Update user via email and/or phone

Our SDK supports switching the identified user via email and/or phone (at least one identifier must be provided). Calling this method will automatically clear all identifiers previously associated with the current user, and associate the current user with the new identifier(s) you provide. This ensures that all subsequent events and messages are attributed to the newly identified user.

#### Swift
```
// Update user with both email and phone
attentiveSdk.updateUser(email: "user@example.com", phone: "+15551234567") { result in
    switch result {
    case .success:
        // print("User updated successfully with email and phone")
        break
    case .failure(let error):
        // print("User update failed: \(error.localizedDescription)")
        break
    }
}
```

#### Objective-C
```
// Update user with email
[attentiveSdk updateUserWithEmail:@"user@example.com"
                            phone:nil
                         callback:^(ATTNAPIResult *result) {
    if (result.success) {
        // NSLog(@"User updated successfully with email");
    } else {
        // NSLog(@"User update failed: %@", result.error.localizedDescription);
    }
}];
```

### Managing User Identity

As discussed above, the SDK provides three methods for managing user identity within your app:

- **`identify()`** – Add or enrich information about the current user.  
- **`clearUser()`** – Clear all identifiers for the current user (used on logout).  
- **`updateUser()`** – Switch to a different user (automatically calls `clearUser()` first).  

Common use cases:

### 1. Anonymous user (default state)  
No action required. The SDK automatically tracks events as anonymous until identifiers are provided.  

### 2. First login (user provides email and/or phone)  
Call `identify()` to attach identifiers (email, phone, or both) to the current anonymous user.  

```
// first-time login
attentiveSdk?.identify([
  ATTNIdentifierType.email: "user@example.com",
  ATTNIdentifierType.phone: "+15551234567"
])
```

### 3. User logs out  
Call `clearUser()` to remove identifiers. If your app uses Attentive push notifications, this also detaches the push token from the logged-out user.

```swift
// user logs out
attentiveSdk?.clearUser()
```

### 4. A different user logs in on the same device  
Call `updateUser(email:phone:callback:)`. This clears the old identifiers automatically and sets the new identifiers accordingly.  
```
// switching to a different user on the same device
attentiveSdk?.updateUser(email: "newuser@example.com", phone: "+15559876543") { result in
    switch result {
    case .success:
        print("Switched to new user")
    case .failure(let error):
        print("Failed to update user: \(error.localizedDescription)")
    }
}
```

### Notes  
- If the same person logs in again with the same identifiers, the SDK will continue to treat the device as belonging to them.  
- At least one identifier (`email` or `phone`) must be provided when calling `identify` or `updateUser`.  
- Use `updateUser` only when switching users; otherwise prefer `identify` for enriching the current user’s profile.  

## Step 3 - Record user events

Call Attentive's event functions whenever important events happens in your app, so that Attentive can better understand user behaviors, trigger journeys, and attribute revenue accurately.

The SDK currently supports `ATTNPurchaseEvent`, `ATTNAddToCartEvent`, `ATTNProductViewEvent`, and `ATTNCustomEvent`.

### Event Metadata Fields

#### ATTNItem

| Field              | Type               | Required | Description                          |
| ------------------ | ------------------ | -------- | ------------------------------------ |
| `productId`        | `String`           | Yes      | The product's unique identifier      |
| `productVariantId` | `String`           | Yes      | The product variant's identifier     |
| `price`            | `ATTNPrice`        | Yes      | The item's price                     |
| `productImage`     | `String?`          | No       | URL of the product image             |
| `name`             | `String?`          | No       | The product name                     |
| `quantity`         | `Int`              | No       | The quantity (default: 1)            |
| `category`         | `String?`          | No       | The product category                 |

#### ATTNPrice

| Field      | Type               | Required | Description                                  |
| ---------- | ------------------ | -------- | -------------------------------------------- |
| `amount`   | `NSDecimalNumber`  | Yes      | The price value                              |
| `currency` | `String`           | Yes      | The currency code (e.g. `"USD"`)             |

> **Note:** `ATTNPrice.price` and `init(price:currency:)` are deprecated in favor of `amount` and `init(amount:currency:)`. See [MIGRATION_GUIDE.md](MIGRATION_GUIDE.md).

#### ATTNOrder

| Field     | Type     | Required | Description                   |
| --------- | -------- | -------- | ----------------------------- |
| `orderId` | `String` | Yes      | The order's unique identifier |

#### ATTNCart

| Field        | Type      | Required | Description                   |
| ------------ | --------- | -------- | ----------------------------- |
| `cartId`     | `String?` | No       | The cart's unique identifier  |
| `cartCoupon` | `String?` | No       | A coupon code applied to cart |

#### ATTNPurchaseEvent

| Field   | Type          | Required | Description                              |
| ------- | ------------- | -------- | ---------------------------------------- |
| `items` | `[ATTNItem]`  | Yes      | The item(s) purchased                    |
| `order` | `ATTNOrder`   | Yes      | The order associated with the purchase   |
| `cart`  | `ATTNCart?`   | No       | The cart the purchase was made from      |

#### ATTNAddToCartEvent

| Field      | Type          | Required | Description                            |
| ---------- | ------------- | -------- | -------------------------------------- |
| `items`    | `[ATTNItem]`  | Yes      | The item(s) added to cart              |
| `deeplink` | `String?`     | No       | A deeplink URL to the product          |

#### ATTNProductViewEvent

| Field      | Type          | Required | Description                            |
| ---------- | ------------- | -------- | -------------------------------------- |
| `items`    | `[ATTNItem]`  | Yes      | The item(s) viewed                     |
| `deeplink` | `String?`     | No       | A deeplink URL to the product          |

#### ATTNCustomEvent

| Field        | Type                | Required | Description                                                  |
| ------------ | ------------------- | -------- | ------------------------------------------------------------ |
| `type`       | `String`            | Yes      | The event name (case-sensitive, no special characters)        |
| `properties` | `[String: String]`  | Yes      | Key-value pairs of metadata (keys and values case-sensitive)  |

#### Swift
```swift
let price = ATTNPrice(amount: NSDecimalNumber(string: "15.99"), currency: "USD")

// Create the Item(s) that was/were purchased
let item = ATTNItem(productId: "222", productVariantId: "55555", price: price)

// Create the Order
let order = ATTNOrder(orderId: "778899")

// Create PurchaseEvent
let purchase = ATTNPurchaseEvent(items: [item], order: order)

// Finally, record the event!
ATTNEventTracker.sharedInstance().record(event: purchase)
```

#### Objective-C
```objective-c
ATTNItem* item = [[ATTNItem alloc] initWithProductId:@"222" productVariantId:@"55555" price:[[ATTNPrice alloc] initWithAmount:[[NSDecimalNumber alloc] initWithString:@"15.99"] currency:@"USD"]];

ATTNOrder* order = [[ATTNOrder alloc] initWithOrderId:@"778899"];

ATTNPurchaseEvent* purchase = [[ATTNPurchaseEvent alloc] initWithItems:@[item] order:order];

[[ATTNEventTracker sharedInstance] recordEvent:purchase];
```
---
For `ATTNProductViewEvent` and `ATTNAddToCartEvent,` you can include a `deeplink` in the init method or the property to incentivize the user to complete a specific flow.

#### Swift
```swift
// Init method
let addToCart = ATTNAddToCartEvent(items: items, deeplink: "https://mydeeplink.com/products/32432423")
ATTNEventTracker.sharedInstance()?.record(event: addToCart)

// Property
let productView = ATTNProductViewEvent(items: items)
productView.deeplink = "https://mydeeplink.com/products/32432423"
ATTNEventTracker.sharedInstance()?.record(event: productView)
```

#### Objective-C
```objective-c
// Init Method
ATTNAddToCartEvent* addToCart = [[ATTNAddToCartEvent alloc] initWithItems:items deeplink:@"https://mydeeplink.com/products/32432423"];
  [[ATTNEventTracker sharedInstance] recordEvent:addToCart];

// Property
ATTNProductViewEvent* productView = [[ATTNProductViewEvent alloc] initWithItems:items];
productView.deeplink = @"https://mydeeplink.com/products/32432423";
[[ATTNEventTracker sharedInstance] recordEvent:productView];
```
---

You can also implement `CustomEvent` to send application-specific event schemas. These are simply key/value pairs which will be transmitted and stores in Attentive's systems for later use. Please discuss with your CSM to understand how and where these events can be use in orchestration.

#### Swift
```swift
// ☝️ Init can return nil if there are issues with the provided data in properties
guard let customEvent = ATTNCustomEvent(type: "Concert Viewed", properties: ["band": "Myrath"]) else { return }
ATTNEventTracker.sharedInstance()?.record(event: customEvent)
```

#### Objective-C
```objective-c
ATTNCustomEvent* customEvent = [[ATTNCustomEvent alloc] initWithType:@"Concert Viewed" properties:@{@"band" : @"Myrath"}];
[[ATTNEventTracker sharedInstance] recordEvent:customEvent];
```

## Step 4 - Integrate With Push

> If Attentive is not your push provider, initialize the SDK with `pushEnabled: false` and skip this step — see [Opting out of push](#opting-out-of-push-for-apps-that-dont-use-attentive-for-push) under Step 1.

#### Swift

Show push permission prompt:
```
attentiveSdk?.registerForPushNotifications { granted, error in
    if let error = error {
        // Handle error (e.g. logging)
    }
    if granted {
        // Permission granted, proceed with registration-dependent logic
    } else {
        // Permission denied
    }
}
```

Push registration:
```
func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
  UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
    guard let self = self else { return }
    let authStatus = settings.authorizationStatus
    attentiveSdk?.registerDeviceToken(deviceToken, authorizationStatus: authStatus, callback: { data, url, response, error in
      DispatchQueue.main.async {
        self.attentiveSdk?.handleRegularOpen(authorizationStatus: authStatus)
      }
    })
  }
}
```

Handle when push registration fails:
```
func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
    attentiveSdk?.failedToRegisterForPush(error)
}
```

Handle incoming push:
```
func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {

    UNUserNotificationCenter.current().getNotificationSettings { settings in
      let authStatus = settings.authorizationStatus
      DispatchQueue.main.async {
        switch UIApplication.shared.applicationState {
        case .active:
          self.attentiveSdk?.handleForegroundPush(response: response, authorizationStatus: authStatus)

        case .background, .inactive:
          self.attentiveSdk?.handlePushOpen(response: response, authorizationStatus: authStatus)

        @unknown default:
          self.attentiveSdk?.handlePushOpen(response: response, authorizationStatus: authStatus)
        }
      }
    }
    completionHandler()
}
```

#### Objective-C

Show push permission prompt:
```
[self.attentiveSdk registerForPushNotifications];
```

Handle when push registration fails:
```
[self.attentiveSdk registerForPushFailed:error];
```

Handle incoming push: 
```
- (void)userNotificationCenter:(UNUserNotificationCenter *)center
didReceiveNotificationResponse:(UNNotificationResponse *)response
         withCompletionHandler:(void (^)(void))completionHandler
{
    [[UNUserNotificationCenter currentNotificationCenter]
      getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {

        UNAuthorizationStatus authStatus = settings.authorizationStatus;

        dispatch_async(dispatch_get_main_queue(), ^{
            UIApplicationState state = [UIApplication sharedApplication].applicationState;
            switch (state) {
                case UIApplicationStateActive:
                    [self.attentiveSdk
                        handleForegroundPushWithResponse:response
                                 authorizationStatus:authStatus];
                    break;

                case UIApplicationStateBackground:
                case UIApplicationStateInactive:
                    [self.attentiveSdk
                        handlePushOpenWithResponse:response
                            authorizationStatus:authStatus];
                    break;

                default:
                    [self.attentiveSdk
                        handlePushOpenWithResponse:response
                            authorizationStatus:authStatus];
                    break;
            }
        });
    }];
    completionHandler();
}
```

#### Sample push payload with deep link and image support

```
{
  "aps": {
    "alert": {
      "title": "Welcome to Attentive",
      "body": "Get 10% off your first in-app purchase!"
    },
    "sound": "default",
    "mutable-content": 1
  },
  "attentiveCallbackData": {
    "attentiveData": "<base64-encoded attentive payload>",
    "attentive_open_action_url": "https://www.example.com/promo",
    "attentive_message_title": "Welcome to Attentive",
    "attentive_image_url": "https://cdn.example.com/images/promo-banner.jpg",
    "attentive_message_body": "Get 10% off your first in-app purchase!"
  }
}
```

### Deep Link Support

When a notification is tapped, the SDK extracts the deep-link URL (`attentive_open_action_url`), broadcasts it via `ATTNSDKDeepLinkReceived`, and stores it for `consumeDeepLink()`. Optionally, the SDK can also open the URL on your app's behalf — opt in with:

```
attentiveSdk.automaticallyOpensPushDeepLinks = true
```

When opted in:

- **Custom-scheme URLs** (e.g. `myapp://cart`) are handed to the system, which routes them into your app's existing URL handlers (`application(_:open:options:)` / `scene(_:openURLContexts:)`).
- **Http(s) URLs** are opened as [universal links](https://developer.apple.com/documentation/xcode/allowing-apps-and-websites-to-link-to-your-content) only. If your app has registered for the link's domain, it is delivered through your app's `NSUserActivity` handlers; the user is never sent to the browser.

This means that if your app already handles its URL schemes or universal links, push deep links work with no additional wiring — matching the behavior of our Android SDK.

> **⚠️ Only opt in if your app does not already navigate itself.** If your app navigates in response to the `ATTNSDKDeepLinkReceived` notification or `consumeDeepLink()`, leave `automaticallyOpensPushDeepLinks` at its default (`false`), or the same URL will be handled twice (once by your code, once by the SDK).

If you handle navigation yourself (the default — e.g. navigate later, or wait until the user is logged in), use one of the options below. The SDK always broadcasts and stores the URL regardless of this setting.

#### Option 1: Observe the ATTNSDKDeepLinkReceived notification
```
NotificationCenter.default.addObserver(
 self,
 selector: #selector(didReceiveDeepLink(_:)),
 name: .ATTNSDKDeepLinkReceived,
 object: nil
)

@objc private func didReceiveDeepLink(_ notification: Notification) {
  guard let url = notification.userInfo?["attentivePushDeeplinkUrl"] as? URL else { return }
  // handle navigating to the link in your app
}
```

#### Option 2: Consume deep link when your app is ready to navigate. This will consume and delete the deep link stored in SDK
```
let sdk = ATTNSDK(domain: "YOUR_DOMAIN", mode: .production)
attentiveSdk = sdk

if let url = attentiveSdk.consumeDeepLink() {
  // handle navigating to the link in your app
}
```

## Inbox

> **Note:** The inbox is currently an MVP. Please contact your CSM to discuss access before enabling it in production.

The inbox is on by default. To turn it off, pass `inboxEnabled: false` at init:

#### Swift
```swift
ATTNSDK.initialize(domain: "myCompanyDomain", mode: .production, inboxEnabled: false) { result in
  // ...
}
```

#### Objective-C
```objective-c
ATTNSDK *sdk = [[ATTNSDK alloc] initWithDomain:@"myCompanyDomain" mode:@"production" pushEnabled:YES inboxEnabled:NO];
```

The inbox runs only when both `inboxEnabled` and `pushEnabled` are `true`, so `pushEnabled: false` turns it off too. When the inbox is off, the SDK sends no inbox requests, even after a push token registers. `inboxView()` and `inboxStateStream` show an empty inbox instead of a loading state, and the unread count stays at 0. The SDK logs a warning that names the flag that turned it off.

An in-app message center that renders messages Attentive delivers to a user. Each message has a title, body, timestamp, read/unread state, and optionally an image and a deep-link URL. The SDK provides both a **drop-in UI** and a **reactive state stream** so you can build your own.

> New installs automatically see messages targeted at the general audience — nothing needs to be wired up server-side for a user to have inbox content.

**Requirements**
- iOS 15+
- SDK initialized (see [Step 1](#step-1---sdk-initialization)). Inbox fetches are a no-op until a `visitorId` is available.
- Attentive push set up: `pushEnabled` left at its default of `true`, with `registerDeviceToken(_:authorizationStatus:callback:)` and `failedToRegisterForPush(_:)` called from your app delegate. The inbox is tied to the device's push token, so inbox requests wait until one is registered and then run on their own.
  - **While waiting:** the inbox is in its loading state and the unread count stays at 0. A fresh install sees this until APNs returns the first token and Attentive has registered it. If you build your own UI from `inboxStateStream`, `.loading` can mean the inbox is waiting for a token.
  - **When no token is coming:** after `failedToRegisterForPush(_:)`, the inbox shows as empty instead and makes no requests. A token registered later still loads it. With `pushEnabled: false` the inbox is off (see above).

### Option A — Drop-in UI

The fastest integration: one call renders the list, empty/loading states, swipe-to-delete, swipe-to-toggle-read, pull-to-refresh, and infinite scroll.

**UIKit**
```swift
@objc private func inboxButtonTapped() {
    guard let inboxVC = sdk.inboxViewController() else { return }
    navigationController?.pushViewController(inboxVC, animated: true)
}
```

**SwiftUI**
```swift
import SwiftUI
import ATTNSDKFramework

struct InboxScreen: View {
    let sdk: ATTNSDK
    var body: some View {
        sdk.inboxView()
    }
}
```

Unread rows get a bold title and a leading blue dot; read rows don't. The dot's color, the swipe background, and the list background are themeable — see [Customization](#customization). Tapping a row fires click tracking, broadcasts `ATTNSDKInboxMessageTapped`, and opens the message's `actionURL` (universal links resolve into their app; other https links fall back to the browser). Set `sdk.automaticallyOpensInboxDeepLinks = false` to keep the tracking and broadcast but skip the SDK-driven open.

### Show an unread badge

The SDK exposes the server-authoritative unread count two ways so you can pick whichever fits your codebase. All inbox APIs are Swift-only.

**UIKit (no async/await):** `sdk.inboxUnreadCount` is a plain synchronous property, and `.ATTNSDKInboxUnreadCountChanged` fires on every change. Same-value writes are deduped, so a re-fetch that returns the same count doesn't churn your badge.

```swift
override func viewDidLoad() {
    super.viewDidLoad()

    NotificationCenter.default.addObserver(
        forName: .ATTNSDKInboxUnreadCountChanged,
        object: sdk,        // filter to this SDK instance; pass nil to observe all
        queue: .main
    ) { [weak self] note in
        let count = note.userInfo?["attentiveInboxUnreadCount"] as? Int ?? 0
        self?.updateBadge(count)
    }

    // Paint the initial state — no await, no Task
    updateBadge(sdk.inboxUnreadCount)

    // Kick off a fetch so the observer has something to deliver. Reading `inboxUnreadCount`
    // is passive — it doesn't itself trigger a network call. The README recommends calling
    // this on app launch and after a push open regardless.
    Task { await sdk.refreshInboxUnreadCount() }
}

private func updateBadge(_ count: Int) {
    badgeView.isHidden = count == 0
    badgeLabel.text = "\(count)"
}
```

**SwiftUI / async-first codebases:** subscribe to `inboxStateStream` and read `unreadCount` when you want the freshest value. Every fetch, mutation, and refresh flows through the stream.

```swift
Task { [weak self] in
    guard let sdk = self?.sdk else { return }
    for await _ in await sdk.inboxStateStream {
        let count = await sdk.unreadCount
        await MainActor.run { self?.updateBadge(count) }
    }
}
```

Call `await sdk.refreshInboxUnreadCount()` on app launch and after a push open to force-refresh from the server.

### Customization

**Fonts and colors** — pass an `InboxStyle`:
```swift
let style = InboxStyle(
    titleFont: .system(size: 16, weight: .semibold),
    bodyFont: .system(size: 14),
    timestampFont: .caption,
    textColor: .primary,
    background: Color(.systemGroupedBackground),
    unreadIndicator: .pink,
    swipeBackground: .pink
)
sdk.inboxView(style: style)
```

Use the other initializer when the three text roles need different fonts or colors:
```swift
let style = InboxStyle(
    title: .init(font: .headline, color: .primary),
    body: .init(font: .subheadline, color: .secondary),
    timestamp: .init(font: .caption, color: .secondary),
    background: Color(.systemGroupedBackground),
    unreadIndicator: .pink,
    swipeBackground: .pink
)
```

Every knob is optional and defaults to what the inbox rendered before it existed, so existing integrations are unaffected:

| Knob | Default | Applies to |
| --- | --- | --- |
| `title` / `body` / `timestamp` | `.headline`/`.primary`, `.subheadline`/`.secondary`, `.caption`/`.secondary` | Font and color per text role |
| `background` | `nil` — keeps the system list background | Background behind the message list |
| `unreadIndicator` | `nil` — resolves to `.blue` | The leading dot on unread rows |
| `swipeBackground` | `nil` — resolves to `.blue` | Background revealed by the leading swipe (mark read/unread) |

The trailing delete swipe always uses the system destructive red and isn't themeable.

All three colors are `Color?`, and passing `nil` explicitly is the same as omitting the argument. That's mainly for wrappers and abstraction layers that always construct a full `InboxStyle` from separately-optional inputs — they can forward an absent color straight through rather than hardcoding a copy of the SDK's default:

```swift
InboxStyle(
    background: backgroundColor.map(Color.init(uiColor:)),
    unreadIndicator: unreadIndicatorColor.map(Color.init(uiColor:)),
    swipeBackground: swipeBackgroundColor.map(Color.init(uiColor:))
)
```

Note that `nil` means something slightly different per knob: `background` keeps the *system* list background, while `unreadIndicator` and `swipeBackground` take the *SDK's* own default blue.

> **The navigation bar isn't part of `InboxStyle`.** The SDK only sets the inbox's navigation *title*; the bar's background and title color come from your app's `UINavigationBar` appearance. `background` fills the list up to the safe-area edges and shows through a translucent bar, so if you set a custom background, style your nav bar to match.
>
> The SDK owns the title *string*, and sets it in all four of the inbox's states (loading, loaded, empty, and error). Both `inboxView()` and `inboxViewController()` expect the navigation container to come from your app, so if you wrap the inbox in your own `NavigationStack`/`UINavigationController` and set a title on it, `Inbox` wins throughout. Present the inbox on its own navigation destination unless you're happy with that title.

> **`background` on iOS 15.** Hiding a `List`'s own scroll background requires `.scrollContentBackground(.hidden)`, which is iOS 16+. On iOS 15 the SDK colors the message rows, but the area below the last row keeps the system background. Everything else in the table above applies identically on iOS 15.

> **Dark mode.** With `background` left at `nil` the inbox follows the system appearance — white in light mode, black in dark mode. Setting a fixed `background` opts out of that, so pick text colors that stay legible against it (or supply a color that adapts, e.g. one from an asset catalog with a dark variant). This differs from the Android SDK, whose inbox defaults to a fixed white background; a cross-platform integration that sets dark text for Android should set `background` on iOS too.

**Custom tap handling** — takes over navigation entirely; click tracking still fires:
```swift
sdk.inboxView { message in
    // route however you want
    router.open(message.actionURL)
}
```

**Broadcast-driven navigation** — if your app already navigates on `ATTNSDKInboxMessageTapped`, turn off SDK-driven opening so the same URL isn't handled twice (tracking + broadcast fire either way):
```swift
sdk.automaticallyOpensInboxDeepLinks = false
```

### Option B — Build your own UI

Subscribe to `inboxStateStream` — the single source of truth — and call the mutation APIs to change state:

```swift
for await state in await sdk.inboxStateStream {
    switch state {
    case .loading:                       // initial fetch in flight
    case .loaded(let messages):          // render; empty list is .loaded([])
    case .error:                         // first fetch failed; retry
    }
}

// Mutations (all optimistic; revert on failure)
await sdk.markRead(for: message.id)
await sdk.markUnread(for: message.id)
await sdk.delete(messageID: message.id)

// Call this on tap when using your own UI (built-in UI already does)
await sdk.markClicked(for: message.id)

// Paging and refresh (built-in UI already does both)
await sdk.loadMoreInboxMessages()   // when the last row appears; no-op if nothing more or already loading
await sdk.refreshInboxMessages()    // pull-to-refresh: re-fetches page 1 and the unread count
let canLoadMore = await sdk.hasMoreInboxMessages
for await isLoadingMore in await sdk.inboxLoadingMoreStream { /* show/hide a footer spinner */ }
```

New pages and refreshed lists arrive as a new `.loaded` on `inboxStateStream`, so keep rendering from the stream.

> **Don't call `refreshInboxMessages()` right after `clearUser()` or `updateUser(...)`.** The server identifies the inbox partly by push token, and the token may still be linked to the previous user for a moment, so an immediate reload can show that user's messages. After those calls the SDK clears the list, and when a push token is involved it re-fetches only the unread count; reload messages on the next user action, such as reopening the inbox or pull-to-refresh.

### Public API cheat sheet

| API | Purpose |
|---|---|
| `inboxStateStream: AsyncStream<InboxState>` | Reactive state: `.loading` / `.loaded([Message])` / `.error` |
| `allMessages: [Message]` | Snapshot accessor (async) |
| `unreadCount: Int` | Server-authoritative unread count (async) |
| `inboxUnreadCount: Int` | Synchronous mirror of `unreadCount` (Swift, UIKit-friendly) |
| `.ATTNSDKInboxUnreadCountChanged` | Notification posted when the unread count changes |
| `refreshInboxUnreadCount()` | Refresh the count from the server |
| `refreshInboxMessages()` | Re-fetch page 1 and the count (pull-to-refresh) — required for custom UI, automatic for `inboxView()` |
| `loadMoreInboxMessages()` | Fetch and append the next page — required for custom UI, automatic for `inboxView()` |
| `hasMoreInboxMessages: Bool` | Whether more pages are available (async) |
| `inboxLoadingMoreStream: AsyncStream<Bool>` | Next-page fetch in flight, for a footer spinner |
| `markRead(for:)` / `markUnread(for:)` / `delete(messageID:)` | Mutations (optimistic) |
| `markClicked(for:)` | Click tracking — required for custom UI, automatic for `inboxView()` |
| `inboxView(style:onMessageTap:)` | SwiftUI drop-in |
| `inboxViewController(style:onMessageTap:)` | UIKit drop-in |
| `automaticallyOpensInboxDeepLinks: Bool` | SDK-driven URL opening on row tap (default `true`) |
| `inboxEnabled: Bool` | Whether the inbox runs, set at init (default `true`; also needs `pushEnabled`) |

For a working example, see `Bonni/AttentiveExample/ProductViewController.swift` (badge + push-to-open).

## Step 5 - Email & SMS Subscription Support

### Manage subscriptions for email and phone numbers

Our SDK allows you to directly manage marketing subscriptions for emails and phone numbers. Your app is solely responsible for displaying any required legal information. To opt users in or out, you must provide at least one of either an email address or a phone number. Phone numbers must be in E.164 format.

Examples for creating or removing a subscription (opt in with email, opt out with phone number):

#### Swift
```
let attentiveSdk = ATTNSDK(domain: "YOUR_DOMAIN", mode: .production)

// Opt in a user using their email address and phone.

attentiveSdk.optInMarketingSubscription(email: "user@example.com", phone: "+15551234567") { _, _, response, error in
    if error == nil {
        // print("Opt-in successful")
    } else {
        // print("Opt-in failed: \(error)")
    }
}

// You can also opt in using only a single identifier (email or phone).
attentiveSdk.optInMarketingSubscription(email: "seconduser@example.com") { _, _, response, error in
    if error == nil {
        // print("Opt-in successful")
    } else {
        // print("Opt-in failed: \(error)")
    }
}

// Opt out a user who previously opted in (via email, phone, or both).
// The same parameters apply here. Pass whichever identifiers were used for opt-in.
attentiveSdk.optOutMarketingSubscription(email: "user@example.com", phone: "+15551234567") { _, _, response, error in
    if error == nil {
        // print("Opt-out successful")
    } else {
        // print("Opt-out failed: \(error)")
    }
}
```

> [!IMPORTANT]
> Please do not include a static/hard-coded SMS or email while testing as this will cause all push tokens to associate to the same user profile.

#### Objective-C
```
ATTNSDK *attentiveSdk = [[ATTNSDK alloc] initWithDomain:@"YOUR_DOMAIN"
                                                   mode:ATTNSDKModeProduction];
// Opt in with email
[attentiveSdk optInMarketingSubscriptionWithEmail:@"user@example.com"
                                         callback:^(NSData *data, NSURL *url, NSURLResponse *response, NSError *error) {
    if (!error) {
        // NSLog(@"Email opt-in successful");
    } else {
        // NSLog(@"Email opt-in failed: %@", error);
    }
}];

// Opt out with phone
[attentiveSdk optOutMarketingSubscriptionWithPhone:@"+15551234567"
                                          callback:^(NSData *data, NSURL *url, NSURLResponse *response, NSError *error) {
    if (!error) {
        // NSLog(@"Phone opt-out successful");
    } else {
        // NSLog(@"Phone opt-out failed: %@", error);
    }
}];
```

### Pixel-tracking consent (EU only)

EU customers subject to email pixel-tracking consent requirements can pass the shopper's choice via `trackingConsent:` on `optInMarketingSubscription`. See the [help article](https://help.attentive.com/hc/en-us/articles/51464632390804-France-Email-Privacy-Compliance-Update) for background.

```swift
attentiveSdk.optInMarketingSubscription(
    email: "user@example.com",
    phone: nil,
    trackingConsent: .accepted
) { _, _, response, error in
    // ...
}
```

Values: `.accepted`, `.declined`, or `.unspecified` (default, backend decides). `optOutMarketingSubscription` does not accept a consent parameter — consent is captured at opt-in.

Existing call sites that don't pass `trackingConsent:` continue to work unchanged — they default to `.unspecified`.

## Step 6 (optional) - Show Creatives

#### Swift

```swift
sdk.trigger(view) { status in
  switch status {
  // Status passed to ATTNCreativeTriggerCompletionHandler when the creative is opened sucessfully
  case ATTNCreativeTriggerStatus.opened:
    print("Opened the Creative!")
  // Status passed to the ATTNCreativeTriggerCompletionHandler when the Creative has been triggered but it is not opened successfully. 
  // This can happen if there is no available mobile app creative, if the creative is fatigued, if the creative call has been timed out, or if an unknown exception occurs.
  case ATTNCreativeTriggerStatus.notOpened:
    print("Couldn't open the Creative!")
  // Status passed to ATTNCreativeTriggerCompletionHandler when the creative is closed sucessfully
  case ATTNCreativeTriggerStatus.closed:
    print("Closed the Creative!")
  // Status passed to the ATTNCreativeTriggerCompletionHandler when the Creative is not closed due to an unknown exception
  case ATTNCreativeTriggerStatus.notClosed:
    print("Couldn't close the Creative!")
  default:
    break
  }
}
```

#### Objective-C

```objective-c
// Load the creative with a completion handler.
[sdk trigger:self.view
     handler:^(NSString *triggerStatus) {
      if ([triggerStatus isEqualToString:ATTNCreativeTriggerStatus.opened]) {
        NSLog(@"Opened the Creative!");
      } else if ([triggerStatus isEqualToString:ATTNCreativeTriggerStatus.notOpened]) {
        NSLog(@"Couldn't open the Creative!");
      } else if ([triggerStatus isEqualToString:ATTNCreativeTriggerStatus.closed]) {
        NSLog(@"Closed the Creative!");
      } else if ([triggerStatus isEqualToString:ATTNCreativeTriggerStatus.notClosed]) {
        NSLog(@"Couldn't close the Creative!");
      }
    }];
```
#### Swift

```swift
// Alternatively, you can load the creative without a completion handler
sdk.trigger(view)
```

#### Objective-C

```objective-c
[sdk trigger:self.view];
```

### Trigger a Specific Creative

You can display a specific sign-up unit by passing its creative ID to the `trigger` method. This is useful when you want to show different creatives based on where the user is in your app (e.g., a different sign-up unit on the home screen vs. a product page).

#### Swift

```swift
// Trigger a specific creative by ID
sdk.trigger(view, creativeId: "YOUR_CREATIVE_ID")

// Trigger a specific creative by ID with a completion handler
sdk.trigger(view, creativeId: "YOUR_CREATIVE_ID") { status in
  switch status {
  case ATTNCreativeTriggerStatus.opened:
    print("Opened the Creative!")
  case ATTNCreativeTriggerStatus.notOpened:
    print("Couldn't open the Creative!")
  case ATTNCreativeTriggerStatus.closed:
    print("Closed the Creative!")
  case ATTNCreativeTriggerStatus.notClosed:
    print("Couldn't close the Creative!")
  default:
    break
  }
}
```

#### Objective-C

```objective-c
// Trigger a specific creative by ID
[sdk trigger:self.view creativeId:@"YOUR_CREATIVE_ID"];

// Trigger a specific creative by ID with a completion handler
[sdk trigger:self.view creativeId:@"YOUR_CREATIVE_ID" handler:^(NSString *triggerStatus) {
  if ([triggerStatus isEqualToString:ATTNCreativeTriggerStatus.opened]) {
    NSLog(@"Opened the Creative!");
  } else if ([triggerStatus isEqualToString:ATTNCreativeTriggerStatus.notOpened]) {
    NSLog(@"Couldn't open the Creative!");
  } else if ([triggerStatus isEqualToString:ATTNCreativeTriggerStatus.closed]) {
    NSLog(@"Closed the Creative!");
  } else if ([triggerStatus isEqualToString:ATTNCreativeTriggerStatus.notClosed]) {
    NSLog(@"Couldn't close the Creative!");
  }
}];
```

### Read emails submitted in a creative

Set `creativeEmailLeadHandler` to get the email address each time a user submits one in a creative, for example to prefill your sign-up form. The handler is called on the main queue with an `ATTNCreativeEmailLead`, which has the submitted `email`, the `creativeId` of the creative it was submitted in, and the creative's full message in `rawPayload`.

#### Swift

```swift
sdk.creativeEmailLeadHandler = { lead in
  guard let email = lead.email else { return }
  print("User submitted \(email) in creative \(lead.creativeId ?? "unknown")")
}
```

#### Objective-C

```objective-c
sdk.creativeEmailLeadHandler = ^(ATTNCreativeEmailLead *lead) {
  if (lead.email != nil) {
    NSLog(@"User submitted %@ in creative %@", lead.email, lead.creativeId);
  }
};
```

> [!NOTE]
> The handler is called when a user submits an email page of a creative, and when a page that asks for email and phone together is submitted with an email the creative didn't already have. An email already reported since the creative was last triggered isn't reported again from a later page.
>
> A lead means the user *submitted* an email, not that they're a new subscriber. Submitting an address that's already subscribed calls the handler again, so dedupe if you need to. The address is passed through as the creative sent it: surrounding whitespace is trimmed, but letter case is kept. A user who has already given an email isn't asked for it again, so their next creative doesn't call the handler.

> [!IMPORTANT]
> Not every creative type reports email submissions. Canvas creatives don't, so the handler isn't called for emails submitted in them.

### Fatigue rules

Fatigue rules are evaluated by the Attentive backend. The `ATTNSDK.skipFatigueOnCreative`
property (and the `SKIP_FATIGUE_ON_CREATIVE` environment variable) are deprecated, have no
effect, and will be removed in a future major version.

To force a specific creative to display while debugging, trigger it by creative ID. This
bypasses all fatigue rules evaluated by the backend:

```swift
sdk.trigger(view, creativeId: "your-creative-id", handler: nil)
```

## Other functionalities

### Switch to another domain

Reinitialize the SDK with a different domain. Please contact your CSM for this use case.

#### Swift

```swift
let sdk = ATTNSDK(domain: "domain")
sdk.update(domain: "differentDomain")
```

#### Objective-C

```objective-c
ATTNSDK *sdk = [[ATTNSDK alloc] initWithDomain:@"domain"];
[sdk updateDomain: @"differentDomain"];
```


## Changelog

Click [here](https://github.com/attentive-mobile/attentive-ios-sdk/blob/main/CHANGELOG.md) for a complete change log of every released version.
