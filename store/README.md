# App Store listing

Everything on the product page, per language (`en-GB`, `da`):

- texts: `name.txt`, `subtitle.txt`, `promotional_text.txt` (can change any time), `description.txt`, `keywords.txt`, URLs
- `screenshots/`: 6.9" iPhone, framed with a caption. Raw shots come from the Store screenshots workflow (push
  `store/**`); set the evening clock with `statusbar.py`, then `frame.py all <raw folder>`. Captions: `captions.json`.
- `previews/`: the app preview video and its poster frame. Raw clips come from the Store previews workflow (push
  `preview/**`); `preview/make.py <clips> store` cuts them.
- `header.png`: the product page header (3840x1646), from `header/header.py`. Upload it in App Store Connect
- `event/`, `event-solar/`: In-App Events (texts, schedule, art from `event.py`). Workflow App Store, action `event` with `event` = the folder, then `submitevents` sends them to App Review on their own.
  (Header and Search Results); the API has no call for it.

The App Store workflow applies texts (`apply`), screenshots (`screenshots`) and previews (`previews`) to the
version given as `version`. Media can only change while a version is being prepared, not while it is in review.
