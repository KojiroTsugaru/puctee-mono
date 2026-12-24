# Puctee Backend API

A FastAPI-powered backend service for lateness prevention iOS application. This project demonstrates modern backend development practices, complex database relationships, real-time notifications, and location-based services.

> 📱 **Frontend Repository**: The iOS app for this backend is on [puctee](https://github.com/KojiroTsugaru/puctee).

## 🚀 Project Overview

Puctee Backend is a comprehensive social planning API that helps friends coordinate meetups with built-in accountability features. Users can create plans, invite friends, set penalties for tardiness, and track attendance through location-based check-ins. The platform promotes punctuality and reliability through gamified trust scoring and social accountability.

## 🛠️ Tech Stack

- **Framework**: FastAPI (Python 3.11+)
- **Database**: PostgreSQL (Supabase) with SQLAlchemy (Async ORM)
- **Authentication**: JWT tokens with bcrypt password hashing
- **Notifications**: Apple Push Notification service (APNs)
- **Server**: Railway
- **Cache**: Supabase Realtime (or Redis if needed)
- **Storage**: Supabase Storage
- **Testing**: pytest with FastAPI TestClient
- **Documentation**: Auto-generated OpenAPI/Swagger docs

## 🏗️ Architecture

The Puctee backend follows a modern cloud architecture using Railway and Supabase.

```mermaid
flowchart LR
    user["iOS App (SwiftUI)"]
    
    subgraph Railway ["Railway"]
        API["FastAPI Server"]
        Env["Environment Variables"]
    end
    
    subgraph Database ["Database"]
        Supabase["Supabase PostgreSQL"]
        Realtime["Supabase Realtime"]
    end
    
    subgraph Storage ["Storage"]
        ObjectStorage["Supabase Storage"]
    end

    APNs["Apple Push Notification Service"]

    %% Request flow
    user -- "HTTPS / JSON" --> API
    API -- "SQL (Async)" --> Supabase
    API -- "WebSocket" --> Realtime
    API -- "Object Operations" --> ObjectStorage
    API -- "Read Secrets" --> Env
    user -- "Download public images" --> ObjectStorage

    %% Notification flow
    API -- "Send Push Notification" --> APNs
    APNs -- "Push Message" --> user
```

## ✨ Features

- **User Authentication**: JWT-based secure authentication and user management
- **Friend System**: Send/accept friend requests with bidirectional relationship management
- **Plan Management**: Create events, invite participants, track attendance status
- **Location Services**: GPS-based check-ins for plan verification
- **Accountability System**: Penalty management with proof submission for tardiness
- **Trust Scoring**: Gamified reliability tracking based on punctuality history
- **Real-time Notifications**: Local iOS arrival reminders and APNs for invitations and penalty requests
- **Complex Relationships**: Advanced SQLAlchemy patterns with eager loading optimization

### Supabase Storage setup

Create a public Storage bucket named `images`, then set these server environment variables:

```env
SUPABASE_URL=https://your-project-ref.supabase.co
SUPABASE_SECRET_KEY=sb_secret_...
SUPABASE_STORAGE_BUCKET=images
```

The secret key belongs only in the backend environment. Do not add it to the iOS app or commit it to source control. A legacy `SUPABASE_SERVICE_ROLE_KEY` is also supported.

## 📚 API Documentation

### Key Endpoints
- **Authentication**: `/auth/login`, `/auth/signup`, `/auth/refresh`
- **Users**: `/users/me`, `/users/me/trust-stats`
- **Friends**: `/friends/invite`, `/friends/accept/{invite_id}`, `/friends/{friend_id}`
- **Plans**: `/plans/`, `/plans/list`, `/plans/{plan_id}/checkin`

## 🚀 Getting Started

### Prerequisites

- Python 3.11+
- Node.js 18+ (for Wrangler CLI)
- Cloudflare account (free tier available)
- Neon or Supabase account (for PostgreSQL database)

### Option 1: Deploy to Railway (Recommended)

Railway provides the easiest deployment experience with full FastAPI support.

#### Quick Start

1. **Push to GitHub**
   ```bash
   git push origin main
   ```

2. **Deploy to Railway**
   - Visit [railway.app](https://railway.app)
   - Click "New Project" → "Deploy from GitHub repo"
   - Select `puctee-mono` repository
   - Set root directory: `puctee-backend`

3. **Configure Environment Variables**
   - Add all variables from `.env.example`
   - Railway Dashboard → Variables

4. **Done!**
   - Your API will be at: `https://your-project.up.railway.app`

**Full Guide**: [Railway Deployment Guide](./RAILWAY_DEPLOYMENT.md)

---

### Option 2: Local Development

#### 1. Clone and Setup

```bash
git clone https://github.com/KojiroTsugaru/puctee-backend.git
cd puctee-backend
python3 -m venv venv
source venv/bin/activate
pip install -r requirements.txt
```

#### 2. Configure Environment Variables

Copy `.env.example` to `.env` and fill in your credentials:

```bash
cp .env.example .env
```

Edit `.env`:
```env
DATABASE_URL="postgresql://postgres:password@localhost:5432/puctee"
SECRET_KEY="your_secret_key_here"
APNS_AUTH_KEY="-----BEGIN PRIVATE KEY-----\n...\n-----END PRIVATE KEY-----"
# ... other variables
```

Set `APNS_AUTH_KEY` to the full contents of your Apple `.p8` key. If your hosting provider only
accepts single-line values, encode line breaks as literal `\n` sequences.

#### 3. Run Database Migrations

```bash
alembic upgrade head
```

#### 4. Run the Application

```bash
uvicorn app.main:app --reload
```

The API will be available at `http://127.0.0.1:8000`.

#### 5. Running Tests

```bash
pytest
```

## 📝 License

This project is part of a portfolio showcase. Feel free to use as reference for your own projects.

## 🤝 Contributing

This is a portfolio project demonstrating advanced FastAPI development patterns, complex database relationships, and real-time notification systems.

---

**Built with ❤️ using FastAPI, SQLAlchemy, and modern Python development practices**

## Arrival check-in rollout

The app schedules a local notification at the confirmed plan start. Sound and vibration follow the device settings. Opening Puctee within the first minute starts check-in even if notifications are disabled. When the app is already open, the user must tap the reminder. A participant’s device needs a successful refresh to learn about edits on another device.

- Coordinate the client and server release. Older clients depend on silent pushes and cannot perform the new flow. Have participants update and sync upcoming plans before their first check-in. The historical AWS scheduler account is closed according to the December 22, 2026 retirement review. Rolling back cannot restore silent reminders. Keep APNs for unrelated notifications.
- Apply `alembic upgrade head` before starting the new server. Railway already does this. Revision `ae91fb0123cd` excludes existing plans that have started at migration time. Existing future plans and new plans are eligible.
- Keep the API running continuously with lifespan enabled. The single Uvicorn process in `railway.json` starts the worker immediately and rescans every 30 seconds after the previous run. Downtime delays missed results until restart. Additional API processes also scan, with PostgreSQL row locks preventing double counting.
- `GET /api/plans/arrival-reminders` returns the authenticated participant’s pending schedule. `POST /api/plans/{plan_id}/arrival` accepts latitude and longitude from start inclusive until 60 seconds exclusive, using server time. It returns distance in kilometers, arrival status and both trust levels. A bodyless POST replays the original result or finalizes a miss after expiry. A missed check has null distance. If a response is lost, iOS retains the reminder metadata for that account across launches and retries on reopening. It clears this metadata on confirmation or logout and never persists check-in coordinates.
- Run `python -m pytest tests/test_arrival.py` with the development dependencies. Set `ARRIVAL_TEST_DB` to an isolated PostgreSQL asyncpg URL to include concurrency tests. Tests use a temporary schema per case.

Before release, verify alert presentation, haptics, cold launch, dismissal, denied location access, overlapping plans, logout and background location sharing on an iPhone. Confirm that an ignored reminder results in one required penalty without reopening the app.
