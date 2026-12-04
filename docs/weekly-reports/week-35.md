Accomplishment for the Week

Task / Activity | Description of Work Done | Output / Evidence
--- | --- | ---
Backend Notification Inbox | Continued the Week 34 plan by adding backend notification service, controller, and routes as the source of truth for delivery and history. | Backend Notification Inbox API
Unified Notification Center | Reworked the client notification screen and repository to read from the backend inbox instead of client-only feed data. | Unified Notification Center
Tenant and Role Security | Added middleware and Firestore rules to derive tenant and role from trusted server context, with supporting security tests. | Hardened Multi-Tenant Rules

Individual Contribution

Team Member | Contribution
--- | ---
LG John Labalan | • Built the backend-owned notification inbox and sync endpoints.<br>• Reworked the notification center to use backend data.<br>• Hardened tenant and role validation with server-derived context.

Issues Encountered and Actions Taken

Issue/Concern | Action Taken / Resolution
--- | ---
Notifications depended on client-only state and were inconsistent across devices. | Moved inbox storage and delivery history to the backend.
Client-supplied tenant identity could be spoofed. | Derived tenant and role from verified tokens and server user records.

Plan for the Next Week

Planned Task | Expected Output
--- | ---
Add per-user pin, ignore, remove, and preference controls for notification records. | Notification Preference Controls.
Update SMS settings and daily summary-related configuration. | SMS Settings Module.
Remove the composite index dependency and allow the Firebase Hosting origin in backend CORS. | Stable Notification Sync.
Add shared PDF generation, print, and share support for report documents. | Report PDF Module.
