# Privacy and network access

Hashbrown opens the files and folders you choose on your Mac. Local link checks read those files without contacting the websites in them. The command-line `hashbrown check` behaves the same way unless you add `--web`.

## Web images

Images with web addresses load from their servers by default. Those servers can learn that you opened a document containing their images. Turn off **Load images from the web** in Settings to leave them as links instead.

## Checking web links

**Check Web Links** in the app and `hashbrown check --web` in the command line contact each linked website to see whether its page responds. Use the local link check when you do not want those requests.

## Updates

Hashbrown uses Sparkle for software updates. A check contacts the [update feed on GitHub Pages](https://tommyent.github.io/hashbrown/appcast.xml). When you download an update, Sparkle fetches the signed disk image from GitHub Releases. These requests do not include your documents or workspace contents.
