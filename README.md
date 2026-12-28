# Puctee Monorepo

A full-stack social planning application with built-in accountability features. This monorepo contains both the FastAPI backend and iOS SwiftUI frontend for Puctee, a platform that helps friends coordinate meetups with location-based check-ins and trust scoring.

## 📁 Repository Structure

```
puctee-mono/
├── puctee-backend/          # FastAPI backend service
│   ├── app/                 # Application code
│   ├── alembic/             # Database migrations
│   ├── tests/               # Backend tests
│   └── README.md            # Backend documentation
│
└── puctee-ios/              # iOS SwiftUI application
    ├── puctee/              # App source code
    ├── puctee.xcodeproj/    # Xcode project
    ├── pucteeTests/         # iOS tests
    └── README.md            # iOS documentation
```

## 🚀 Quick Start

### Prerequisites

**Backend:**
- Python 3.11+
- Local PostgreSQL server tools including `pg_config` and `initdb`
- A separate Supabase project with an `images` bucket only for testing uploads

**iOS:**
- macOS
- Xcode (latest stable version)
- iOS 18.5+ (deployment target)

### Setup

#### 1. Clone the Repository

```bash
git clone https://github.com/KojiroTsugaru/puctee-mono.git
cd puctee-mono
```

#### 2. Backend Setup

```bash
cd puctee-backend

python3.11 -m venv .venv
source .venv/bin/activate
pip install -r requirements-dev.txt

# For a new checkout, keep any existing .env intact
cp -n .env.example .env
./scripts/local_db.sh start
python -m alembic upgrade head

# Start the server
uvicorn app.main:app --reload
```

The API will be available at `http://127.0.0.1:8000`

**Backend Documentation:** See [puctee-backend/README.md](./puctee-backend/README.md)

#### 3. iOS Setup

```bash
cd puctee-ios

# Open in Xcode
open puctee.xcodeproj
```

In Xcode:
1. Resolve Swift Package dependencies (`File > Packages > Resolve Package Versions`)
2. Configure environment settings if needed
3. Select a simulator or device
4. Build and run (⌘R)

**iOS Documentation:** See [puctee-ios/README.md](./puctee-ios/README.md)

## 🏗️ Architecture

```mermaid
flowchart TB
    iOS["iOS App (SwiftUI)"] -->|Schedule arrival reminders| Local["Local notifications"]
    iOS -->|HTTPS| API
    subgraph Railway
        API["FastAPI / Uvicorn"]
        Worker["Missed arrival worker"]
    end
    API --> DB["Supabase PostgreSQL"]
    Worker --> DB
    API -->|Upload images| Storage["Supabase Storage"]
    iOS -->|Download images| Storage
    API --> APNs
    APNs -->|Invitations and penalty requests| iOS
```

## ✨ Features

- **User Authentication**: JWT-based secure authentication
- **Friend System**: Send/accept friend requests with bidirectional relationships
- **Plan Management**: Create events, share a link or code, track attendance
- **Location Services**: GPS-based check-ins for plan verification
- **Accountability System**: Penalty management with proof submission
- **Trust Scoring**: Gamified reliability tracking based on punctuality
- **Real-time Notifications**: Local arrival reminders and APNs for friend requests and penalty reviews
- **Modern UI**: Built with SwiftUI for native iOS experience

## 🛠️ Tech Stack

### Backend
- **Framework**: FastAPI (Python 3.11+)
- **Database**: PostgreSQL with SQLAlchemy (Async ORM)
- **Authentication**: JWT tokens with bcrypt
- **Notifications**: Apple Push Notification service (APNs)
- **Cloud**: Railway and Supabase
- **Testing**: pytest

### iOS
- **Language**: Swift
- **UI Framework**: SwiftUI
- **Dependency Management**: Swift Package Manager
- **Security**: Keychain for token storage
- **Networking**: Custom API client with JWT handling

## 🧪 Testing

See the [user journey test plan](TEST_PLAN.md) for scenarios, priorities, automation coverage and run instructions.

### Backend Tests
```bash
cd puctee-backend
source .venv/bin/activate
git fetch origin main
./scripts/check_migrations.sh
```

### iOS Tests
Run tests in Xcode:
- Unit tests: `⌘U`
- UI tests: Select test target and run

## 📚 API Documentation

When the backend is running, visit:
- **Swagger UI**: http://127.0.0.1:8000/docs
- **ReDoc**: http://127.0.0.1:8000/redoc

## 🚢 Deployment

### Backend
Railway builds from `puctee-backend`. Its [start command](./puctee-backend/railway.json) applies Alembic migrations before starting Uvicorn. Configure Supabase and APNs in Railway and follow the [arrival rollout checklist](./puctee-backend/README.md#arrival-check-in-rollout) before deploying this branch.

### iOS
Build and distribute via Xcode:
1. Archive the app (`Product > Archive`)
2. Distribute to App Store Connect or TestFlight

## 🤝 Contributing

This is a portfolio project demonstrating:
- Modern full-stack development
- Background processing with FastAPI
- Complex database relationships
- Real-time notifications
- Native iOS development with SwiftUI

## 📝 License

This project is part of a portfolio showcase. Feel free to use as reference for your own projects.

## 📧 Contact

**GitHub**: [@KojiroTsugaru](https://github.com/KojiroTsugaru)

---

**Built with ❤️ using FastAPI, SwiftUI, and modern development practices**
