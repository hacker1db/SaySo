# Use Azure AI Foundry (MAI-Transcribe) with SaySo

SaySo transcribes on your Mac by default. If your team has an Azure AI Foundry resource, SaySo can send dictation to Microsoft's **MAI-Transcribe-2-Streaming** (live WebSocket streaming) or **MAI-Transcribe-2** (fast transcription) model instead. You keep everything else: the shortcut, streaming, cleanup and custom words.

## Set up SaySo (2 steps)

You need the **resource name** from whoever manages your Azure AI Foundry resource. Then:

1. **Sign in to Azure once** in Terminal:

   ```sh
   brew install azure-cli   # skip if `az` is already installed
   az login
   ```

2. **Paste the resource name into SaySo.** Open SaySo from the menu bar, then **Open SaySo… › Speech engine**:
   1. Choose **Azure AI Foundry**.
   2. Paste the resource name, for example `zerobit-speech`. You can also paste its URL, such as `https://zerobit-speech.cognitiveservices.azure.com`.

SaySo checks the resource and picks the model. When it shows **Ready: dictation uses MAI-Transcribe-2 on zerobit-speech**, you're done. Dictate as usual.

SaySo stores no keys. It uses your Azure CLI login, gets a short-lived Microsoft Entra token, and renews it on its own. If the login expires, SaySo keeps working on your Mac (see [When Azure is unavailable](#when-azure-is-unavailable)), and `az login` brings Foundry back.

## What SaySo checks when you paste

| Check | How |
|---|---|
| The resource exists and you can see it | Azure Resource Graph, across every subscription your `az login` can see |
| It can run MAI-Transcribe | Its type is **AIServices** (Foundry) or **SpeechServices**, it has a **custom subdomain**, and it's in a supported region (`centralus`, `eastus2`, `southeastasia`, `swedencentral` for **MAI-Transcribe-2-Streaming**; `centralindia`, `centralus`, `eastus`, `northeurope`, `southeastasia`, `swedencentral`, `westeurope`, `westus`, `westus2` for **MAI-Transcribe-2** / **1.5**) |
| You're allowed to use each model | SaySo probes each model available in that region with one second of silence (**MAI-Transcribe-2-Streaming** over `wss://<resource>.services.ai.azure.com/mai/v1/realtime`, and **MAI-Transcribe-2** / **1.5** over fast transcription) |

Microsoft has no API that lists which MAI models a resource can use, so the silent test is how SaySo finds out. Each model shows **Available** or a reason. To run the same check from Terminal:

```sh
/Applications/Sayso.app/Contents/MacOS/Sayso --foundry-lookup zerobit-speech
```

## When Azure is unavailable

SaySo sends each ~30 seconds of speech to Azure while you talk.

- If a request fails because you're not signed in, you're offline, or Azure is throttling (after two retries), SaySo transcribes that part **on your Mac with Phonon-2**.
- The status line then says **Azure unavailable, using this Mac**.
- You never lose a dictation because of the cloud.
- Phonon-2 stays installed for this reason.

## Privacy

With **Azure AI Foundry** selected, your dictation audio goes to *your organization's* Azure resource, at `wss://<resource>.services.ai.azure.com/mai/v1/realtime` (for **MAI-Transcribe-2-Streaming**) or `https://<resource>.cognitiveservices.azure.com` (for **MAI-Transcribe-2** / **1.5**). It goes nowhere else.

- SaySo's network check (`scripts/check-network.sh`, run in CI) allows only Azure Resource Manager (for the lookup), `*.cognitiveservices.azure.com`, and `wss://*.services.ai.azure.com/mai/v1/realtime`.
- Microsoft's handling of the audio is described in [Data, privacy, and security for Speech to text](https://learn.microsoft.com/en-us/azure/ai-foundry/responsible-ai/speech-service/speech-to-text/data-privacy-security).

Switch back to **On this Mac (Phonon-2)** at any time, and no audio leaves the Mac.

## Cost

Azure bills MAI-Transcribe-2 by the second of audio on a pay-as-you-go **S0** resource. Prices were checked on 2026-11-30:

| Model | Price |
|---|---|
| MAI-Transcribe-2 | **$0.10 per audio hour** (promotional price until 2026-12-31; no price published for after that) |
| MAI-Transcribe-1.5 and standard fast transcription | $0.36 per audio hour |

- **Example:** someone who dictates 2 hours a day for 22 working days a month uses 44 hours, which is **$4.40 a month** at the promotional price, or $15.84 at $0.36.
- The free F0 tier doesn't include fast transcription.
- See the [Azure Speech pricing page](https://azure.microsoft.com/en-us/pricing/details/cognitive-services/speech-services/) for current prices.

## For admins: create the resource and give people access

You need to do this once for a team. These commands are safe to run again. Replace the names, and pick a region where Microsoft offers MAI-Transcribe: `centralindia`, `centralus`, `eastus`, `northeurope`, `southeastasia`, `swedencentral`, `westeurope`, `westus` or `westus2`.

```sh
RG=rg-sayso
NAME=zerobit-speech          # becomes the custom subdomain, so it must be globally unique
LOCATION=eastus

az group create --name "$RG" --location "$LOCATION"

# An AI Foundry (AIServices) resource with a custom subdomain, which Microsoft Entra sign-in requires.
az cognitiveservices account create --name "$NAME" --resource-group "$RG" \
  --kind AIServices --sku S0 --location "$LOCATION" --custom-domain "$NAME" --yes

# Let a person (or, better, a group) transcribe with it. Repeat for each person or group.
SCOPE="$(az cognitiveservices account show --name "$NAME" --resource-group "$RG" --query id -o tsv)"
az role assignment create --role "Cognitive Services Speech User" --scope "$SCOPE" \
  --assignee "someone@yourcompany.com"
```

Role assignments can take a few minutes to apply. Then send people the resource name (`zerobit-speech`) and the [2 steps](#set-up-sayso-2-steps) above.

Notes:
- **Cognitive Services Speech User** is the smallest role that can transcribe. Owner, Contributor and Cognitive Services Contributor **can't** call the transcription API.
- An existing Foundry resource works if it is **AIServices** in a supported region and has a custom subdomain. Many existing resources were created without one, and Microsoft doesn't allow adding it later, so create a new resource in that case.
- SaySo uses no API keys, so you don't have to share any.

## Troubleshooting

| SaySo says | Fix |
|---|---|
| Azure CLI not found | `brew install azure-cli`, then `az login` |
| Azure CLI could not get a token. Run `az login`. | Your sign-in expired: `az logout && az login` (add `--tenant <tenant-id>` if you have several) |
| No Azure AI resource named "…" | Check the spelling. Run `az account list -o table` to see which subscriptions your login can see, and ask your admin to give you access. |
| It is a … resource; MAI-Transcribe needs an AI Foundry (AIServices) or Speech resource | Use an AIServices resource; see [For admins](#for-admins-create-the-resource-and-give-people-access) |
| It has no custom subdomain | Create a new resource with `--custom-domain` |
| Its region, …, is not one where Microsoft offers MAI-Transcribe | Create the resource in a supported region |
| Access denied (403) … Speech User role | Ask your admin to run the `az role assignment create` command above for you, then wait a few minutes |
| Throttled (429) | SaySo retries twice, then uses your Mac for that chunk. Heavy shared use may need a quota increase in Azure. |
| Status line: Azure unavailable, using this Mac | Dictation still works. Check `az login` and your network, then click **Check again** in Speech engine. |

Logs are in `~/Library/Logs/Sayso.log`. Search for `foundry`.
