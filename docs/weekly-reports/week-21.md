Accomplishment for the Week

Task / Activity | Description of Work Done | Output / Evidence
--- | --- | ---
Eatery-Scoped Data Migration | Continued the menu and notification groundwork from Week 20 by moving staff attendance and admin profile records under eatery-owned subcollections. | Eatery-Scoped Staff Data
Notification Screen Foundation | Added the initial notification center and notification settings screens so alerts could be viewed and controlled from one place. | Notification Center Module
Role-Based Access Rules | Updated Firestore rules so staff and admin records were isolated by eatery and role. | Role-Based Access Rules

Individual Contribution

Team Member | Contribution
--- | ---
LG John Labalan | • Migrated staff attendance and admin profiles to eatery subcollections.<br>• Built the first notification center and notification settings screens.<br>• Updated Firestore access rules for eatery and role isolation.

Issues Encountered and Actions Taken

Issue/Concern | Action Taken / Resolution
--- | ---
Menu and staff records were still using legacy top-level paths. | Migrated attendance and admin profiles to eatery-owned subcollections and added migration scripts.
Cross-eatery data exposure was possible under the old rules. | Rewrote Firestore rules to validate eatery ownership and user role.
Notifications had no dedicated screen or settings area. | Added notification and notification settings screens as a foundation for later triggers.

Plan for the Next Week

Planned Task | Expected Output
--- | ---
Finish Android Firebase configuration and manifest updates. | Android Firebase Build.
Add migration and cleanup functions for the eatery-scoped records. | Data Migration Functions.
Continue menu-to-POS data integration from the Week 20 plan. | Better menu and POS workflow.
Refine notification trigger planning for inventory alerts. | Inventory alert trigger design.
