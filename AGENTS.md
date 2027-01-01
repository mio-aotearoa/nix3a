DON'T TOUCH the README.md at the repository root (`/README.md`).
It IS WRITTEN BY HUMAN ONLY.
This is only about that one file. Other READMEs (`README.LLM.md`, `nix-prefix/README.md`, `nix-prefix/ios/README.md`, ...) may be edited, and should be kept accurate.

Avoid duplicating whole files from other projects, unless the file is small. Fetch the project or add it as a Nix flake input instead, and change it with patches (`applyPatches`).
