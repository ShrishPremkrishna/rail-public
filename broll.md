# Finding B-roll and images

Use this when the user says yes to "find B-roll yourself". Licenses were read on each site's own page on 2026-12-15; they change, so check the page again before relying on one.

| Source | Good for | License in one line |
|---|---|---|
| [Pexels](https://www.pexels.com/license/) | vertical stock video and photos; filters for Vertical and 1080p/4K | Free, commercial OK, no credit. Don't sell unaltered copies, show identifiable people in a bad light, or imply endorsement. |
| [Pixabay](https://pixabay.com/service/license-summary/) | video, photos, illustrations; Vertical filter | Free, commercial OK, no credit. No commercial use of visible brands or logos; no standalone resale; some items are AI-generated (labelled). |
| [Coverr](https://coverr.co/license) | lifestyle and tech video; a 9:16 section, much in 4K | Free, commercial OK, no credit. No reselling raw files, no bulk downloads; mixes AI-generated clips with real footage. |
| [Mixkit](https://mixkit.co/license/modal/videoFree/) | polished stock video | Free License clips: commercial OK, no credit. **Some clips are Restricted License: personal use only, no social posts.** Check each clip. |
| [Unsplash](https://unsplash.com/license) | photos only | Free, commercial OK, credit appreciated. No selling without significant changes. Unsplash+ items are paid. |
| [Wikimedia Commons](https://commons.wikimedia.org/wiki/Commons:Reusing_content_outside_Wikimedia) | real places, people, history, science | Per file. CC0/public domain: free. CC BY: credit author, license and link. CC BY-SA: same, and the edited video must carry the same license. Skip NC files. |
| [Openverse](https://openverse.org/about) | search across CC images (and audio) | A search engine only: it doesn't verify licenses. Open the original item and check its license there. |
| [NASA](https://www.nasa.gov/nasa-brand-center/images-and-media/) ([images.nasa.gov](https://images.nasa.gov)) | space, launches, Earth | Generally not copyrighted; credit NASA. No implied endorsement, no NASA logos as branding, no commercial use of astronauts' likeness; third-party items need permission. |
| [Internet Archive](https://help.archive.org/help/rights/) | old film, ads, newsreels (Prelinger) | Per item, no guarantee. Many are non-commercial or need credit; use only items clearly marked public domain or CC. |
| [Library of Congress](https://www.loc.gov/free-to-use/) | historical photos and prints | Free-to-Use sets are rights-free; otherwise read each item's "Rights and Access". Credit the source. |
| [National Archives](https://www.archives.gov/global-pages/privacy.html) | US government film and photos | Works made by the government are public domain; donated material may be restricted. Check the item. |
| Getty, Shutterstock, Storyblocks | anything | Paid per clip or subscription: ask before spending. |

**The real thing** (a product, a person, an event, a meme): look for the maker's own media first: the company's press kit or newsroom, the creator's own site, the original upload. A creator owns their footage, and YouTube's and TikTok's terms forbid downloading other people's videos without permission. Use it only if the user has the rights or the creator's permission, or the user decides to (it's their call, and their risk). Link the original in the project either way.

## Rules

- Prefer vertical footage, or horizontal footage whose subject survives a 9:16 crop, at 1080p or higher (4K crops better). Check the frame rate matches the edit.
- Check the license on the actual file's page, not the site's general claim. Watch for: credit required, non-commercial, share-alike, editorial only, identifiable people, logos.
- Record each file with its URL, license and credit line: `python3 tools/project.py add NAME FILE --broll --about ... --source URL --license L --credit C`. Put required credits in the delivery note.
- Ask before downloading. Show the user what you found (links or a contact sheet with `tools/look.py`) before building the edit around it.
- Never rip from Instagram, TikTok or YouTube without the user's say.
- Generated images or video only if the user approves the cost.
