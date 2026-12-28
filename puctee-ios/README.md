# Puctee

Puctee helps friends choose a meeting point, share an invitation and check in when the meetup starts.

## Features

-   Sign up and sign in with email, Apple or Google.
-   Create a plan, reuse a past meeting point and invite friends by link or code.
-   Preview the meeting point by name and open the map after joining.
-   Choose whether to share your location with participants during the 15 minutes before a meetup.
-   See your own trust, streak and lateness. Your record stays private.
-   Check notifications for friend requests, invitations and proof to review.

## Technologies Used

-   **Swift:** The primary programming language.
-   **SwiftUI:** Apple's declarative UI framework for building native iOS applications.
-   **Xcode:** The integrated development environment (IDE) for macOS.
-   **Swift Package Manager:** For dependency management (indicated by `Package.resolved`).
-   **Networking:** Custom API client for interacting with backend services (e.g., authentication, plans, users, friends, location services).
-   **Keychain:** For secure storage of sensitive user data (e.g., authentication tokens).
-   **JWT:** JSON Web Token handling for secure API communication.

## Installation

To get a local copy up and running, follow these simple steps.

### Prerequisites

-   Xcode 26 or newer with Swift 6.2 or newer. CI uses Xcode 26.3.
-   macOS
-   iOS 18.5+ (minimum deployment target)

### Setup

1.  **Clone the repository:**
    ```bash
    git clone https://github.com/KojiroTsugaru/puctee-mono.git
    cd puctee-mono/puctee-ios
    ```

2.  **Open the project in Xcode:**
    Open the `puctee.xcodeproj` file located in the `puctee-ios` directory.

3.  **Resolve Swift Packages:**
    Xcode should automatically resolve any Swift Package Manager dependencies. If not, go to `File > Packages > Resolve Package Versions`.

4.  **Generate the environment settings** from the `puctee-ios` directory.
    Use public Google OAuth client IDs for each environment.

    ```sh
    python3 configure.py <<'JSON'
    {
      "staging": {
        "google_ios_client_id":"<staging iOS client ID>",
        "google_server_client_id":"<staging web client ID>"
      },
      "production": {
        "google_ios_client_id":"<production iOS client ID>",
        "google_server_client_id":"<production web client ID>"
      }
    }
    JSON
    ```

    This generates the ignored `BuildEnvironment.swift`, `GoogleStaging.xcconfig`
    and `GoogleProduction.xcconfig` in `puctee/Environment`. Preserve existing
    settings before regenerating. Omit either configuration to disable that build.
    The app uses the API for storage and live location. Existing `project`
    and `key` values are ignored. Never supply a server secret.

    Debug shows a STAGING badge and uses the staging Railway API and sandbox APNs.
    Release uses production and distribution APNs. Both use `com.ktsugaru.puctee`.
    Installing one replaces the other. The first launch after switching removes
    pending and delivered notifications. Sign in again after upgrading from the
    old unscoped Keychain. Verify push delivery on a signed physical device.

    Register the [Google iOS client](https://developers.google.com/identity/sign-in/ios/start-integrating)
    for the app bundle ID. Use a separate client pair for each environment. The
    generator derives the reversed callback scheme and keeps it separate from
    `puctee://invite`. Use the corresponding settings in the [backend](../puctee-backend/README.md#provider-sign-in).
    Enable [Sign in with Apple](https://developer.apple.com/documentation/authenticationservices/implementing-user-authentication-with-sign-in-with-apple)
    for the App ID and refresh the provisioning profiles before signing.
    The simulator-only values in the iOS workflow cannot authenticate live providers.

    The [localized Google button](https://developers.google.com/identity/branding-guidelines)
    uses the unmodified logo from the pinned Google Sign-In SDK. Its [Google Sans](https://github.com/google/fonts/tree/main/ofl/googlesans)
    Medium font includes printable ASCII at weight 500, optical size 18 and grade 0.
    The [SIL Open Font License](puctee/GoogleSans-OFL.txt) ships with the app.

5.  **Build the Project:**
    In Xcode, go to `Product > Build` or use the shortcut `⌘B`.

6.  **Select a Target and Run:**
    Select a simulator or a connected iOS device as the run target in Xcode and click the 'Run' button (▶️).

## Usage

Once the application is running on a simulator or device:

1.  **Sign Up/Log In:** Create a new account or log in with existing credentials.
2.  **Explore Home Screen:** View upcoming plans and notifications.
3.  **Create a Plan:** Use the plan editor to set up new events, invite friends, and define details.
4.  **Manage Friends:** Add new friends and view your existing friend list.
5.  **View Profiles:** Check out user profiles and trust statistics.

## Project Structure

-   `puctee/App/`: Main application entry point and routing.
-   `puctee/Assets.xcassets/`: Contains all image assets and app icons.
-   `puctee/Entities/`: Core data models for the application (e.g., `Plan`, `User`, `Location`).
-   `puctee/Environment/`: Environment-specific configurations.
-   `pucteeTests/` and `pucteeUITests/` exercise the app with synthetic data. See the [journey test plan](../TEST_PLAN.md) for fixture setup and signed-device checks.
-   `puctee/Utils/`: Utility classes including networking, keychain management, and managers for various app functionalities.
-   `puctee/Views/`: SwiftUI views organized by feature (e.g., `Auth`, `Home`, `PlanEditor`, `Profile`).

## Contributing

Contributions are welcome! Please fork the repository and create a pull request with your changes. Ensure your code adheres to the existing style and passes all tests.

## License

[Specify your license here, e.g., MIT License]