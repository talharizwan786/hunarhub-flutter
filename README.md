# HunarHub

HunarHub is a cross-platform Flutter and Firebase marketplace application that connects customers with verified local skilled service providers—including Electricians, Plumbers, Carpenters, AC Technicians, Tutors, and Painters—with live booking management, real-time GPS tracking, private in-app chat, and role-based dashboards.

---

## Key Features

### Customer Experience
- **Role-Based Authentication:** Sign up and log in as a Customer or Worker via Firebase Authentication, with role-gated routing.
- **Worker Discovery & Profiles:** Browse nearby workers by category, inspect hourly rates, ratings, skills, portfolio items, verified status, and base64-encoded profile avatars.
- **Service Booking & History:** Schedule appointments with custom descriptions, estimated totals, live booking status updates (`Pending`, `Accepted`, `CompletionPending`, `Completed`, `Rejected`), and synced booking deletion.
- **Task Completion Verification & Ratings:** Confirm whether a worker completed the job (`Yes/No`), record cash payments, and submit star ratings that dynamically update worker earnings and review averages.
- **Live Location & ETA Tracking:** Track accepted workers on the way and detect arrival proximity in real time.

### Worker Experience
- **Online/Offline Availability & Service Radius:** Toggle live availability, set hourly rates (PKR), service radius (km), bio, skills, and portfolio titles.
- **Real-Time Job & Earnings Dashboard:** Receive live booking requests, accept or reject jobs, trigger customer completion verification, and view KPIs (pending requests, accepted/completed counts, verified cash earnings, and average rating).
- **Live GPS Broadcasting:** Streams worker coordinates via `geolocator` while a job is active (`Accepted`) and updates arrival status automatically.
- **Profile Photo Upload:** Pick and compress gallery images using `image_picker` and store them directly in Firestore.
- **Actionable Alerts:** Real-time notification bell with unread badges for new bookings, cancellations, and direct chat jump links.

### In-App Messaging & Admin
- **Real-Time Private Chat (`ChatScreen`):** Direct Firestore message threads (`dm_<uid1>_<uid2>`) shared between customers and workers with read receipts, timestamps, and push notification triggers.
- **Admin Dashboard:** Administrative oversight screen for managing platform users, worker verification, and activity.

---

## Tech Stack & Packages

| Layer | Technology / Package | Purpose |
| :--- | :--- | :--- |
| **Framework** | Flutter (Dart) | Cross-platform UI (Android, iOS, Web, Windows, Linux, macOS) |
| **Backend & Database** | Cloud Firestore (`cloud_firestore`) | Real-time bookings, worker profiles, chat threads, and notifications |
| **Authentication** | Firebase Auth (`firebase_auth`) | Email/password user authentication and session management |
| **Location Services** | Geolocator (`geolocator`) | Live worker GPS tracking and arrival distance calculation |
| **Media Handling** | Image Picker (`image_picker`) | Gallery photo selection for worker profile pictures |
| **UI & Theme** | Material Design (`app_theme.dart`) | Responsive layouts (`ResponsiveContainer`) with custom teal (`#0F6E56`), amber (`#EF9F27`), mint (`#E1F5EE`), and charcoal (`#2C2C2A`) palette |

---

## Project Structure

```text
hunarhub/
├── lib/
│   ├── main.dart                          # App entry point & Firebase initialization
│   ├── models/
│   │   └── hunar_models.dart              # Data models (WorkerItem, WorkerJobRequest, ChatMessageItem)
│   ├── services/
│   │   └── hunar_firestore_service.dart   # Firestore helpers & notification creation
│   ├── theme/
│   │   └── app_theme.dart                 # AppColors, ThemeData & ResponsiveContainer
│   └── screens/
│       ├── screen1_role_selection.dart    # Customer / Worker role entry screen
│       ├── screen2_auth.dart              # Login & registration flow
│       ├── screen3_customer_home.dart     # Customer home, worker list & booking history
│       ├── screen4_worker_profile.dart    # Public worker profile, skills, portfolio & reviews
│       ├── screen5_book_service.dart      # Service booking form & cost estimator
│       ├── screen6_chat.dart              # Real-time Firestore 1-to-1 chat screen
│       ├── screen7_worker_dashboard.dart  # Worker KPIs, job requests, GPS tracking & profile editor
│       └── screen8_admin_dashboard.dart   # Admin management view
├── test/
│   └── widget_test.dart
├── firebase.json
└── pubspec.yaml