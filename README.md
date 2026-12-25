# Estonian ID card on Ubuntu

Installs everything needed to use an Estonian ID card on Ubuntu, and makes sure
the card reader works.

You get the official software from RIA (the Estonian Information System
Authority): **DigiDoc4** for signing documents, and **Web eID** for logging in to
websites. This project only installs and checks it. It is not made by RIA.

## Install

You need Ubuntu **22.04**, **24.04** or **26.04** on an Intel or AMD computer, and
an internet connection.

1. Plug in the card reader and insert the ID card, chip first.
2. Press **Ctrl + Alt + T**. A window opens where you can type.
3. Copy this line, paste it with **Ctrl + Shift + V**, and press **Enter**:

   ```bash
   wget -qO- https://github.com/tooming/ubuntu-estonian-eid-setup/archive/refs/heads/main.tar.gz | tar xz -C ~ && bash ~/ubuntu-estonian-eid-setup-main/install.sh
   ```

4. Type your computer password and press **Enter**. Nothing is shown while you
   type. That is normal.
5. Wait until it says **Finished**. It usually takes a few minutes.

Open **DigiDoc4** from the applications menu. Your name should appear under
**My eID** (*Minu eID*).

### Logging in to websites

Open [the Web eID page](https://addons.mozilla.org/firefox/addon/web-eid-webextension/)
in Firefox and press **Add to Firefox**. The first time you log in somewhere,
Firefox asks for permission. Allow it.

The Firefox that comes with Ubuntu works on sites that use Web eID. A few older
sites need a different Firefox. See
[RIA's guide](https://www.id.ee/en/help-and-instructions/installing-and-using-software/user-guides-computer-id-software).

## Something does not work

Run this. It checks everything and offers to repair what it can:

```bash
bash ~/ubuntu-estonian-eid-setup-main/verify.sh
```

| It says | What to do |
|---|---|
| **OK** | Nothing. This part works. |
| **NOTE: No card reader is plugged in** | Plug in the reader. Try another USB port. |
| **NOTE: No card found in the reader** | Push the card in fully, chip first. Wipe the chip with a soft cloth. |
| **FAIL**, and it offers a repair | Press **Enter** to accept. |
| **FAIL: Some software is missing** | Run the install line again. That is always safe. |

Still stuck? RIA's support line helps with the ID-card software: **+372 666 8888**
on weekdays, 8.30–17.00. The installer's log is in
`~/.local/state/ubuntu-estonian-eid-setup/install.log`.

## Which card readers work

Nearly all USB readers sold for ID cards, and the readers built into many laptops.
The technical name is *CCID*. There is a
[full list](https://ccid.apdu.fr/ccid/section.html). A Gemalto PC Twin Reader has
been used with a real ID card on Ubuntu 26.04.

## Remove

```bash
bash ~/ubuntu-estonian-eid-setup-main/uninstall.sh
```

Your documents are not touched.

## For the curious: what goes wrong without this

On Ubuntu 26.04 the card service (`pcscd`) runs as its own user instead of root.
A rule in the `libccid` package gives that user access to card readers, but only
at the moment a reader is plugged in. If the reader was already plugged in when
the software was installed, the service gets `LIBUSB_ERROR_ACCESS` and DigiDoc4
says that there is no reader.

The usual advice, `udevadm trigger`, does not help. It sends a `change` event, and
the rule only accepts `add`. This tool reloads the rules and sends `add`, only to
the card readers that are blocked. The service keeps its restrictions, and the
reader is not opened up to everyone.

If Ubuntu's rules do not cover a reader at all, the tool adds one rule of its own,
in `/etc/udev/rules.d/99-ubuntu-estonian-eid.rules`.

## Tests

`bash tests/run.sh` uses fake commands and changes nothing. GitHub also does a real
installation on every supported Ubuntu, with a pretend USB card reader that is
plugged in before the software is installed.

## Licence

MIT. The ID-card software itself has its own licences.
