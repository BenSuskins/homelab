# Personal Media shelves

Media uses the current Plex user's recent viewed library entries (up to 40 per movie or show section with TMDB identifiers) and the loaded personal Seerr requests. It tries up to three distinct titles from each source for recommendations and genre counts. It sends title IDs to the configured Seerr service and keeps the resulting shelves in memory. No new API key is required.

Repeated titles, history matches, requests and known library copies are excluded across personal shelves. Hidden gems are recommendations rated at least 7 with 30–500 votes. The shelf appears when at least three qualify.

A missing Plex connection or unsupported GUID leaves request-based suggestions available. Pull to refresh Media after watching something. Existing popular, trending and upcoming shelves remain independent of these filters.
