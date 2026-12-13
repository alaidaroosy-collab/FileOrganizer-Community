# Contributing

Bug reports, documentation improvements, and focused pull requests are welcome.

Include macOS/Swift versions, reproducible steps, expected behavior, and sanitized logs. Use synthetic media or disposable copies. Never upload client media, credentials, biometric indexes, or private project paths.

Run `swift test` for Swift changes and `python3 -B -m unittest discover -s tools/facesearch/tests` for Python changes with optional dependencies installed. Add focused regression coverage and report checks you could not run.

Keep changes small. Preserve path guards, overwrite protection, backups, and explicit confirmations. Test deletion changes only on temporary fixtures.
