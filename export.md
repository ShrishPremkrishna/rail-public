# Export

Use these examples for social exports. Choose the source preset on an explicit canvas for original framing. Check current platform requirements before quoting them.

| | Instagram Reels | TikTok | YouTube Shorts |
|---|---|---|---|
| Canvas | **1440×2560** | same master, or 1080×1920 | same master, or 1080×1920; 2160×3840 only if the footage holds 4K |
| Frame rate | footage's real rate, 30–60 | footage's real rate, 23–60 | footage's real rate, up to 60 |
| Video | H.264 High, yuv420p 8-bit, constant frame rate, CRF 17 | same | same |
| Color | SDR BT.709 tagged on primaries, transfer and matrix; tv range | same | same |
| GOP | closed, half the frame rate, 2 B-frames (stated preference, not a rule) | no rule published | same as Instagram |
| Audio | AAC-LC stereo 48 kHz, 256 kb/s | same | same |
| Loudness | −14 LUFS integrated, true peak ≤ −1 dBTP | same | same |
| Length | 3 s–15 min (API limit; app unstated) | up to 60 min | 3 min max |

Why 1440×2560: "Edits and Instagram are optimized for 2k60fps video" ([Instagram, 2026-11-05](https://edits.instagram.com/blog/fixing-pixelated-videos/)), and Instagram "will prioritize playback up to" 2K, HDR and 60 fps ([creators.instagram.com](https://creators.instagram.com/blog/best-camera-settings-instagram-reels/)). That is a preference, not a pixel limit. Instagram's own floor is 720 px and 30 fps ([help.instagram.com](https://help.instagram.com/1038071743007909)). TikTok asks for "1080p or higher" ([Creator Academy](https://www.tiktok.com/creator-academy/en/article/Filming-High-Quality-Videos)). YouTube's encoding settings are [here](https://support.google.com/youtube/answer/1722171?hl=en).

**Frame rate.** Export at the footage's real rate: 60 for true 60, `60000/1001` for 59.94, 30 for 30. Never interpolate to fake 60. In a mixed edit, use the main footage's rate; slower clips repeat frames, which is fine but isn't "60 fps". Instagram's minimum is 30, so 24/25 fps footage goes out at 30 with repeated frames.

**Footage smaller than the canvas.** Still render at 1440×2560 so captions and graphics are drawn sharp. Scale each source once, from the original, with `lanczos`; never upscale a finished 1080 render. Don't tell the user the footage gained detail. If the footage's short side is under 1080, say it will look soft.

**No HDR, no 10-bit.** Tone-map HDR phone footage to SDR BT.709; platforms make their own SDR copies and colors can shift.

**Loudness.** No platform publishes a target for organic posts; YouTube turns audio above about −14 LUFS down. Mix to −14 LUFS integrated with a static gain change (not a dynamic leveler), and keep true peak at or below −1 dBTP: limit to −1.5 dB before the AAC encode, which overshoots slightly. `tools/check.py` measures both.

## Encode (Instagram example)

Set `-r` to the footage's real rate and `-g` to half of it. Input is the finished 9:16 edit (or the filter graph that builds it).

```bash
ffmpeg -i edit.mov \
  -vf "scale=1440:2560:flags=lanczos:out_color_matrix=bt709:out_range=tv,format=yuv420p,setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709:range=tv" \
  -fps_mode cfr -r 60 -c:v libx264 -preset medium -crf 17 -profile:v high -bf 2 -g 30 -flags +cgop \
  -c:a aac -b:a 256k -ar 48000 -ac 2 -map_metadata -1 -movflags +faststart final.mp4
```

`slow` takes about 65% longer than `medium` and measured no better at this CRF. For drafts, end the filter with `scale=540:-2` and use `-preset veryfast -crf 26`.

Keep `setparams`: without it FFmpeg 9.1 left transfer and primaries untagged. Then run `python3 tools/check.py final.mp4 -o DIR`.

## Safe zones at 1440×2560

No platform publishes organic safe zones; these are their ad templates. Keep faces and key words out of them. The caption line (3/7 from the bottom, about 1100 px up) clears all three.

| Platform | Top | Bottom | Left | Right |
|---|---|---|---|---|
| Instagram (14% / 35% / 6%) | 358 | 896 | 86 | 86 |
| TikTok (measured template) | ~320 | ~880 | ~160 | ~160, plus the action rail |
| YouTube Shorts | 384 | 896 | 64 | 256 |
| All three | 384 | 896 | 160 | 256 |

## How to post without losing quality (put this in the delivery note)

- **Instagram:** turn on **Upload at highest quality** (Profile → Menu → Media quality; off by default). Move the file to the phone directly (AirDrop, cable, Files/iCloud Drive), never through chats or a scheduler: one test measured SSIM 0.951 from the app vs 0.912 through Buffer ([lpic.cc](https://lpic.cc/blog/meta-reels-threads-ig-quality-test)). Don't re-edit in the app.
- **TikTok:** turn on **Allow high-quality uploads** (More options) before posting.
- **YouTube Shorts:** upload the exact file through YouTube Studio (the in-app Shorts flow caps at 1080p). HD versions appear after processing; judge quality only then.
- Everywhere: judge on a phone, not from a downloaded copy, which is one lower version.

## Don't claim

- That viewers will get 2K, 4K, 60 fps or HDR; each platform picks the version per video and device.
- That 1440 or any export setting will raise views. Instagram lowers quality for videos that stop being watched, so views drive quality, not the reverse.
- That upscaled footage is sharper.
- That −14 LUFS is a platform rule.
