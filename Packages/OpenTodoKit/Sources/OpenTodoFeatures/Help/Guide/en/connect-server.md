<!-- keywords: login, sign in, api token, cloudflare, url, account, http, https, service token, sign out, oidc, passkey, identity provider, pocketid, keycloak, authentik -->

# Connect your server

You need two things: the address you use to open OpenTodo in a browser, and an API token from the OpenTodo web app.

If you use end-to-end encryption, read [What leaves your device](privacy.md) before signing in. Use the OpenTodo web app to work with encrypted text.

## Create a token

1. Open OpenTodo in your browser.
2. Go to *Settings › Integrations › API tokens*.
3. Create a token with *Full access* and copy it. A read-only token can't save your changes.

## Sign in

1. In Dayline, choose **Connect a Server**.
2. Enter the **Server address**, for example `opentodo.example.com`, and choose **Continue**.
3. Paste your token under **API Token** and choose **Sign In**.

> [!IMPORTANT]
> Dayline supports `http://` only on local networks. HTTP sends your token and tasks without encryption. Use HTTPS whenever possible. For HTTP, check the address on the token screen and allow the connection only on a trusted network. If you go back to the address screen, Dayline asks again.

Dayline then loads a copy of your tasks onto this device. Repeat these steps on each iPhone, iPad or Mac. Apple Watch uses the account on your iPhone.

## If Cloudflare Access protects your server

Dayline notices the protection and asks how to get past it. **Continue in Browser** opens the login in your browser. It works with every sign-in method of your server, such as Google, GitHub, passkeys or your own identity provider like PocketID, Authentik or Keycloak. **Sign In with Email Code** opens the login inside the app, for a one-time PIN by email. With a service token from the server's owner, choose **Use Service Token**. You still need your OpenTodo token afterwards.

## Sign out

Choose **Sign Out…** under **Settings** › **Account & Server**. Your tasks stay on the server and the copy on this device is deleted. Dayline warns you first if some changes haven't been sent.

Signing in fails? See [Fix sign-in problems](fix-sign-in.md).
