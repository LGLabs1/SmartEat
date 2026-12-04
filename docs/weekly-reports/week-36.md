Accomplishment for the Week oct 14

Task / Activity | Description of Work Done | Output / Evidence
--- | --- | ---
Notification Preferences | Added per-user pin, ignore, remove, and preference controls for notification records. | Notification Preference Controls
SMS Settings Refinement | Updated SMS settings and daily summary-related configuration to prepare the next notification phase. | SMS Settings Module
Sync and Hosting Fixes | Removed an unnecessary composite index dependency and allowed the Firebase Hosting origin in backend CORS. | Stable Notification Sync

Individual Contribution

Team Member | Contribution
--- | ---
LG John Labalan | • Added per-user notification actions and preferences.<br>• Added security and persistence tests for notification behavior.<br>• Fixed notification sync and hosting CORS blockers.

Issues Encountered and Actions Taken

Issue/Concern | Action Taken / Resolution
--- | ---
Notification sync required a composite index. | Reworked the sync query to avoid the composite index requirement.
Firebase Hosting requests were blocked by CORS. | Added the Hosting origins to backend CORS configuration.
Users could not control recurring notification noise. | Added per-user ignore, pin, remove, and preference controls.

Plan for the Next Week

Planned Task | Expected Output
--- | ---
Add a server-owned daily SMS summary job and cron authentication. | Daily Summary SMS Job.
Continue notification route and visibility refinement. | Clearer Notification Routing.
Improve compact navigation and narrow-screen headers. | Responsive Navigation Layout.
