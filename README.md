# In.Level

In.Level is a universal SwiftUI level, slope and angle-matching tool for iPhone and iPad.

- Public app name: `In.Level`
- Bundle identifier: `au.h-v.in.level`
- Xcode project: `InLevel.xcodeproj`
- Shared scheme: `InLevel`
- Deployment target: iOS/iPadOS 17.0
- App Store version: `1.2.1`
- Revision: `In.Level v26.12.21.01`

The app uses Core Motion for measurements and StoreKit for purchase access. It has no external SDKs, analytics or advertising.


Codemagic note: this revision reuses the existing team Apple Developer Portal/App Store Connect integration named `In.Sync`. The app is routed to the In.Level App Store Connect record by the signed bundle identifier `au.h-v.in.level`.

## Measurement

Calibrate stores a Level zero for the current face or edge. Reset in Level restores the phone’s default Level position for all orientations. Reference in Match captures a gravity measurement, and Reset in Match clears it. Saved offsets and captures survive relaunch. The app recognises the previous release’s saved calibration and Match settings on upgrade.

For a flat transfer, point the same end of the phone in the same direction on both surfaces. The scope compares both tilt axes. Flat error is the angular separation of the two gravity vectors. On an edge, the signed error measures rotation about the captured edge axis. Match shows the saved target as a dashed ring and the live reading as a filled bubble. MATCHED uses the existing 0.05° tolerance and the number shows the measured residual to three decimals.

Slope is 100 times the tangent of the displayed angle. In Match this is the slope corresponding to the angular error. Tap the instrument or the area around it to enter full screen. Tap again to bring back the controls.

## App Store purchases

Version 1.2 uses two non-consumable products:

| Product | Product ID | Pricing |
| --- | --- | --- |
| 14-day Trial | `au.h-v.in.level.trial` | Free (Tier 0) |
| Full Access | `au.h-v.in.level.full` | Set the one-time price in App Store Connect |

The free trial starts when StoreKit confirms the trial transaction and runs for 14 days from its original purchase date. Restore Purchase uses the same date and also restores a permanent unlock. Production app acquisitions with original build numbers below 1000 retain full access. Keep this boundary fixed in future versions. The first release under the free-download model starts the new build-number range at 1000.

Submit both products with the app update on the existing app record if they haven’t been approved. Confirm both products are available in the target storefront before releasing the free-download update. Coordinate the download price change to Free with the public release of the approved update. Test the two purchases, restore after reinstall, and the paid-user upgrade path before release.

## Build

Extract the ZIP at the repository root. Open InLevel.xcodeproj and select the shared InLevel scheme. The Apple Developer App ID description is In Level. Codemagic assigns the build number and runs the measurement and persistence checks before signing.

GitHub Actions checks pushes and pull requests to `main` by running the regression tests and building the iOS app with Xcode. For a signed IPA, open this project in Codemagic, select **Start new build**, choose branch `main` and workflow **In.Level** (`in-level`), then start the build.

## App Store screenshots

The GitHub workflow captures five portrait views on each device: Level in degrees, Level in slope, Match, Colours, and Full Screen. Download `In.Level-App-Store-Screenshots` from the workflow run. Upload the 1206 × 2622 JPEGs in the `iPhone` folder to the iPhone 6.1″ or 6.3″ section in App Store Connect. Upload the 2064 × 2752 JPEGs in the `iPad` folder to the iPad 12.9″ or 13″ section.
