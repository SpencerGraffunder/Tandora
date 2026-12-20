Play the classic game WITH your friends! Place blocks and clear lines on a single board. Keeps the classic pieces and movement with a unique multiplayer mechanic. Work together to reach the top of the leaderboard. 

# Where to play

- **Web (release):** https://tandora.nuclearquads.com
  - Deployed by CI when a GitHub **Release** is published (Godot Web export →
    GitHub Pages). The deployed `index.html` carries a
    `<!-- build: <tag> <sha> -->` marker so you can confirm what is live.
  - The web client connects to the hosted server automatically; no setup needed.
- **Web (staging):** https://tandora-dev.nuclearquads.com
  - Whatever was last pushed to the default branch, served together with the
    staging game server on the same host. See [docs/environments.md](docs/environments.md).
- **Desktop/iOS:** download the newest GitHub **release** for the production
    build, or the `dev` prerelease for the staging build.

Features:
- 1-8 players
- Multiple local players per device (keyboards + controllers)
- Controller support
- Account-linked usernames on the leaderboards (picked at sign-up, permanent)
- Leader reassignment when the host leaves a lobby
- Native iOS, tvOS, Android, and universal web versions
- Different leaderboard for each player count

# Debugging Setup

- Enable Multiple Instances: 3
- Check all overrides
- Launch Arguments:
  - --headless --display-driver headless
  - --position 0,500 --instance_id=1
  - --position 0,640 --instance_id=2
- Feature Tags:
  - local
  - local
  - local
