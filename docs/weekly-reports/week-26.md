Accomplishment for the Week

Task / Activity | Description of Work Done | Output / Evidence
--- | --- | ---
Firestore Rules for Finance Links | Expanded Firestore rules to cover purchase expense linking and eatery ownership. | Finance Data Rules
Test Harness Stabilization | Mocked Firebase platform behavior so widget tests could run without a real Firebase app. | Stable Widget Test Harness
Data Consistency Checks | Added safeguards to prevent duplicate expense records from repeated purchase actions. | Idempotent Finance Links

Individual Contribution

Team Member | Contribution
--- | ---
LG John Labalan | • Updated Firestore rules for finance and eatery ownership.<br>• Stabilized widget tests with Firebase mocks.<br>• Added duplicate-entry safeguards for finance records.

Issues Encountered and Actions Taken

Issue/Concern | Action Taken / Resolution
--- | ---
Repeated purchase actions could create duplicate expenses. | Added idempotent purchase-to-expense linking.
Widget tests depended on a real Firebase app. | Mocked Firebase platform channels in the test harness.

Plan for the Next Week

Planned Task | Expected Output
--- | ---
Harden backend deployment and remove tracked secrets. | Secure deployment configuration.
Add a backend SMS proxy to resolve web CORS issues. | SMS Proxy API.
Migrate Sage from local Ollama usage to a hosted Gemini setup. | Hosted Sage Chat.
Continue improving AI retry and streaming behavior. | More reliable AI responses.
