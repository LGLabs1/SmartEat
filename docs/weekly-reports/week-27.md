Accomplishment for the Week

Task / Activity | Description of Work Done | Output / Evidence
--- | --- | ---
Secure Deployment Configuration | Continued the Week 26 deployment plan by removing the tracked service account and moving backend configuration toward environment-based secrets. | Secure Backend Deployment
Deployed API Configuration | Pointed the web frontend API base URL to the Render demo backend. | Deployed API Configuration
Backend SMS Proxy | Added a backend SMS proxy for iProg to resolve browser CORS failures. | SMS Proxy API

Individual Contribution

Team Member | Contribution
--- | ---
LG John Labalan | • Removed tracked service account material and hardened backend configuration.<br>• Pointed the web app to the deployed Render backend.<br>• Added an iProgSMS backend proxy to fix web CORS problems.

Issues Encountered and Actions Taken

Issue/Concern | Action Taken / Resolution
--- | ---
A service account file was tracked in the repository. | Removed it and updated configuration to rely on deployment secrets.
Browser requests to iProgSMS were blocked by CORS. | Added a backend SMS proxy endpoint.
The web app still targeted a local API base. | Updated web API configuration to use the Render demo backend.

Plan for the Next Week

Planned Task | Expected Output
--- | ---
Add the frontend SMS service client and API calls for SMS actions. | SMS Service Module.
Migrate Sage chat from Ollama to Gemini with structured chat error handling. | Gemini Sage Chat.
Add the missing chat stream route and retry transient failures. | Stable AI Streaming.
