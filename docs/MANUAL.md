# Brida user manual

Brida helps you organize artificial intelligence models and engines, chat with models and create content on this Mac. You can keep models, caches and generations on the internal disk, on an external disk or on a network volume. Engines, which are programs, are installed on disks connected to this Mac, never on a network volume.

## 1. What Brida is

Brida manages the models and engines you use on this Mac. A **model** generates answers or content. An **engine** is the program that loads and runs the model. To chat or create content you need a model and an engine that suit that task.

Brida shows the available models and engines and guides you through using them. Engines run on this Mac. The models’ files can be on an external or network disk; the computing still happens on this Mac.

Not every engine suits every task. In each section, Brida tells you what’s available and what’s missing.

Brida runs only on Apple Silicon Macs with macOS 27 or later. Creating video requires a Mac with 48 GB of memory or more. The 16 and 32 GB configurations have only been tested in simulation. This version is not notarized by Apple.

## 2. First steps

The first time you open Brida, **Getting started** appears. You can close this window and continue later; Brida remembers the step you were on.

1. In **Use**, choose what you want to use Brida for. You can pick several: **Chat and write**, **Understand images**, **Ask my documents**, **Generate images**, **Create video**, **Voice and narration**, **Clone my voice**, **Transcribe audio**, **Music** or **3D models**.
2. In **Download**, Brida picks a model for each use based on this Mac’s memory and shows what downloads, how much space it takes, how much is free and which licenses have to be accepted. For chatting, the lighter model comes selected because it downloads faster; once it works, Brida offers you the more capable one. **Details** has each model’s license, the program that runs it and the folder: if it doesn’t suit you, click **Change folder…**, choose another disk and confirm with **Save here**. Nothing downloads until you press the install button, which names the licenses if there are any.
3. In **Permissions**, decide whether you want to give Brida **Microphone**, **Control other apps**, **Screen recording** or **Alerts**. Brida asks for each permission only when you click its button, and works without any of them. Click **Review permissions** if you want to check their status.

Use **Back**, **Skip** and **Continue** to move through the steps. If downloads are still pending, the summary shows the progress and offers **Retry** or **Use Brida meanwhile**. If the disk is short of space, it says how much and **Free space** takes you to **Storage**. When everything is ready, click **Finish**. Close the window to leave and continue later, or turn on **Don’t show again** if you don’t want it to appear by itself. In **Settings**, find the **First run** panel and click **Getting started…** to open it again, or **Where to keep models…** to choose which disk they go on.

### After getting started

- Open **Inventory** to see the models Brida has found.
- Open **Engines** to check which engines are installed.
- Open **Assistant** to chat, diagnose a problem or ask your documents.
- Open **Studio** to create content.
- Use Brida’s icon in the menu bar to check activity, memory, downloads and alerts without changing sections.

### What Brida does on its own

| Task | What Brida does | What you decide |
|---|---|---|
| Detect | Reads the models, engines and volumes in the folders you chose. It can also point out available updates. | Which model or engine you want to use. |
| Download | Verifies the files and retries some recoverable failures. | You confirm each download plan. Model weights are never downloaded on their own. |
| Repair | It can solve some known alerts automatically. The **Alerts** panel is inside **Activity** and also appears in the menu bar. | For a full diagnosis, open **Assistant** → **Analyze a model** → **Diagnosis**. Review the plan before confirming a repair. |
| Update | Keeps Brida, the engines and their parts up to date, tests them and goes back to the previous version if they fail. ComfyUI nodes and MLX environments, only if you authorize each one. | You can turn it off for the engines in **Settings** → **Automatic updates** and for the app in **Settings** → **Update Brida**. You confirm the download of model weights. |

If a list takes a while to refresh, wait for the reading to finish. If an error appears, follow the message and see chapter **28. Troubleshooting**.

## 3. Moving around the app

The sidebar groups the sections under **Create**, **Models**, **System**, **Account** and **Search**. **Home** stays at the top. The first nine sections have the shortcuts ⌘1 to ⌘9; the table in the next chapter lists them.

Press ⌘K to **Search Brida**. It finds sections, models, creations, conversations by title, what you saved from X, styles and actions; before you type, it shows what you opened last. Move with the arrow keys: the bottom line tells you what you can do with the selected item and which key does it. On a model, Return opens its details, ⌘ Return loads or unloads it after you confirm, and ⌥ Return takes you to chat or generate with it. You can also ask the Assistant what you typed, which leaves it in the message box without sending it, or search for it by meaning.

You can change the shortcuts in **Settings** → **Shortcuts**. The **View** menu also lets you show or hide the navigation, switch between **Grid** and **Compact list**, and open the search.

The main menus are **Brida**, **File**, **Edit**, **View**, **Model**, **Window** and **Help**. In **Model** you can load the selected model, prepare a download or run a measurement when those actions are available. In **Help**, open **Brida Help** to read the manual; **Keyboard shortcuts** shows every combination.

You can open **Chat**, **Gallery**, **Compare** and **Studio** in their own windows from the app’s actions. If a window is already open, you’ll find it under **Window**.

### Drag, drop and paste

You can bring in a model in several ways: drag a file onto the window, drop it on Brida’s Dock icon, or copy it and press **⌘V** with the focus outside a text field. `.gguf` and `.safetensors` models and MLX folders are added to the **Inventory**. Hugging Face and Civitai links prepare a download. Documents go to **Documents**, and compatible images, videos and audio open in **Studio**.

Only `https` links from `huggingface.co` and `civitai.com`, `.gguf` and `.safetensors` files, and MLX folders containing `config.json` and weights are accepted. **⌘V** doesn’t intercept pasting in text fields: it only acts when the focus isn’t in a field. Brida shows an alert with the reason when it can’t accept an item.

## 4. The sidebar sections

The list follows the order in which the groups appear. The number is each section’s short name; it doesn’t indicate an order.

1. Go through the sidebar by its groups: **Home** stays at the top, and **Create**, **Models**, **System**, **Account** and **Search** sit below.
2. Click a section to open it, or use ⌘1 to ⌘9 for the first nine. The table says what each one is for and its shortcut.
3. To find something by name, press ⌘K to **Search Brida**.
4. The technical details of **Home**, **Usage** and **Storage** are folded under **More details**.

| Group | No. | Section | Shortcut | What it’s for |
|---|---:|---|---|---|
| Home | 01 | **Home** | ⌘1 | See which model is ready and how your Mac is doing, and pick up where you left off. |
| Create | 04 | **Studio** | ⌘4 | Generate images, video, voice, music and 3D content. |
| Create | 05 | **Gallery** | ⌘5 | View and edit your generations. |
| Create | 09 | **Assistant** | ⌘9 | Chat with a model, ask your documents, compare answers or analyze a model. |
| Create | 21 | **Projects** | None | Group conversations, sources and results. |
| Create | 22 | **Work** | None | Have one of your models do things with the files in a folder. |
| Models | 02 | **Inventory** | ⌘2 | View and manage the available models. |
| Models | 03 | **Recommended** | ⌘3 | See suggestions for your inventory and your tasks. |
| Models | 06 | **Downloads** | ⌘6 | Follow, pause or retry downloads. |
| Models | 07 | **Hugging Face** | ⌘7 | Search for models on Hugging Face. |
| Models | 08 | **Civitai** | ⌘8 | Explore models published on Civitai. |
| Models | 19 | **Favorites** | None | Go back to the models you marked as favorites. |
| Models | 20 | **X** | None | See what you saved from the built-in browser, from another app’s Share menu or by copying a link. **Import my bookmarks** opens your X bookmarks in Brida’s browser, scrolls through the page and saves them all; you need to be signed in. **Categories** gather everything about a subject on their own: Blood and Rune are included, and you can create more. **Repositories and links** collects the ones they mention. **Discover**, which is off until you click **Look for news**, brings news on the topics that come up in what you save —projects, models, papers and posts— and also searches X for whatever you type: words, an @account or a post link. None of it is saved until you click **Save**. Each post can be a favorite and have a note and tags; the model adds the first tags and never changes yours. In the X browser, posts you bookmark or whose link you copy are saved right away. With several selected you can move, tag, export or remove them at once, and ⌘Z undoes it. **Check which are no longer in X**, in the section’s menu, marks the ones you removed there; they stay saved here. With **Ask the Assistant** you can talk about all of it without leaving the section. They’re also grouped by topic or by collection, and each one tells you which model, engine or LoRA it mentions and takes you to it. The text model you have turned on writes the summary. |
| System | 10 | **Engines** | None | Review, install and manage engines and their components. |
| System | 11 | **Apps** | None | See the chat and development apps that use your models, and connect another one. |
| System | 12 | **Profiles** | None | Adjust the models’ parameters. |
| System | 13 | **Activity** | None | Review recent actions and their status. |
| System | 14 | **Usage** | None | See how much you use your models, when and which ones. |
| System | 15 | **Storage** | None | See how much room is left on the chosen disk, what takes it up and what you can free. |
| Account | 16 | **Accounts** | None | Connect or disconnect service accounts. |
| Account | 17 | **Settings** | None | Change Brida’s preferences. |
| Search | 18 | **Semantic search** | None | Search by meaning in the available areas. |

**Home**, **Usage** and **Storage** show first what you need to decide. Technical data, such as the engine, tokens or folders, is collapsed under **More details**.

## 5. Inventory and model management

1. Open **Inventory**, find a model and open its details. Check the format, the files, the compatible engine and the status.
2. Click **Load** to start the model. Use **Test** to check that it responds and **Stop** to free resources. **Restart** starts the service again. If an app is using it, Brida tells you which one and what will be interrupted, and you decide: **Stop anyway** or **Cancel**. In the list, each model shows the memory it uses (with “≈”, what a stopped one would need) and is loaded or stopped from its own row. The ones marked “Running” are search or classification services: they start and stop on their own.
3. On compatible models, click **Chat**, **Generate** or **Measure speed** in the details to open that task directly. If the model isn’t installed yet, review and confirm the download plan; Brida chains the download, the installation and opening the destination.
4. In the **Model** menu, you can choose **Load model**, **Measure speed**, **See what will be downloaded** or **Open in…**. The available options depend on the selected model.
5. If the details show an update, click **Prepare update**, review the files that will change and click **Confirm and update** only if you accept the plan.

The details include a map of the model: its engines, the programs that use it, the improvements available, the measurements on this Mac, the failures, what has been posted about it on X and where its files are. A sentence next to the name says whether anything is pending. It only says that all is good if Brida has checked it in the last day; if it couldn’t, it explains why and offers **Check now**, which goes online without downloading anything. Each item has its own action: **Use this one** changes the engine, **Update** prepares the new version and **Set up** opens the connected program. If something isn’t known, the map says why.

If the model is missing vision or the draft model that speeds it up, **Turn on** adds it with the file already on the Mac, and **Download…** first says how much space it takes. Brida tests the model without the improvement and with it: if it doesn’t work, the model stays as it was; if it does, the map shows the speed before and now. **Remove** takes it back to how it was, without deleting the file.

To change the engine, click **Use this one** on the map in the details and confirm the change. To convert or quantize a file, check the expected size, the space and the destination. Brida works on a copy and keeps the original.

## 6. Load, stop and restart: memory and safe mode

Before loading a model, check the available memory and the alert Brida shows. If the model doesn’t fit or the engine can’t start, close other models you’re not using or choose a smaller one. Brida explains why it blocks an action when it can’t continue.

You can turn on **Safe mode** in **Settings**. In this mode Brida doesn’t load engines or start new tasks. Transfers that were already downloading continue. The drafts of some tasks are kept so you can pick them up when you leave safe mode.

See **Recovery after a crash** in **Settings** to find out which drafts were recovered when Brida reopened. It’s only for information: it doesn’t run tasks again on its own.

## 7. Model profiles

A profile stores the settings a model uses when answering. In **Profiles**, select a model to review its options, edit the values or activate a preset. The available presets are **Balanced**, **Precise**, **Creative** and **Code**.

A preset is a ready-made group of settings. Click **Apply preset** to load it and **Save** to keep your changes. Brida validates the values for the model and the engine. The active profile is used in compatible conversations and tools. Each profile says whose values they are: Brida’s, its author’s or yours; and, when known, the ones the model’s author publishes.

## 8. Chatting with models

**Assistant** opens in **Chat** with a model already chosen: the one that’s on or, if there isn’t one, the last one you used. Type your question and attach an image if you need to; if the model is off, Brida turns it on. You can also click one of the three examples: it’s sent right away. The model picker, attachments and send button are inside the message box; reasoning, settings, saved instructions and this manual are under **More**. The conversation stays in the history; you can resume it, organize it and export it.

The Assistant can control Brida from the first message. Ask it “which models are on and how much memory do they use?” or tell it “create an image of a lighthouse at sunset”: it looks at your Mac, uses the right tool and asks before changing or deleting your things, canceling a download, turning off a model to make room for another, going online or spending money. Call your models, engines and apps whatever comes naturally, such as “Qwen4”: if more than one matches, it asks you which. Above each answer, one line says what it did and what didn’t work; click it to see every step and how it ended. If you’d rather it only answered, without accessing your Mac, choose **Just chat** under **More**; that conversation stays that way. In **Settings** → **New conversations** you decide how all of them start. Under **Reasoning**, **Automatic** lets each model think as much as it needs to get the tools right.

The tools are used by OMP, a free program that Brida installs during setup. If it’s missing or doesn’t start, the Assistant still chats, a line below the box says why and its button fixes it; from the next message on, it uses them. A model that can only chat says so there too. If it’s Brida’s model server that isn’t responding, for example while it updates, you don’t need to do anything: the Assistant gets its tools back as soon as it returns.

Check **Internet** in the box to have Brida search before answering. It’s off by default. The first time, it tells you what is sent and to whom: the text of your question, plus the previous one if yours is very short and that one was also searched, to DuckDuckGo or, if it doesn’t answer, to Exa (exa.ai), Parallel or Wikipedia. If it’s about what they cover, also to GitHub, Hugging Face, Hacker News, Stack Overflow or arXiv. None of them asks for an account, but they can stop answering or reach their limit, so now and then all of them may fail. If they say little, Brida opens the first pages to read them. If you paste a link, it opens that page instead of searching; it can’t read pages that ask you to sign in or only show in a browser. If you turned it on when Exa was the only one and Exa fails, the current notice appears: once you accept it, the search repeats on its own. The sources stay below the answer, numbered, and open in your browser. If the conversation belongs to a project or has files, memory or a long text of yours, Brida shows you what it’s going to send and asks you before each search. If it can’t search, it answers anyway and says so. With the box checked, the Assistant can also suggest a search of its own or read a page when it needs to, and always shows it to you first. Reading pages has no quota: your Mac asks for them. Once it has read a page, a model card, a file or anything else you didn’t write yourself, or once you paste a long text, it asks you before every change in that conversation, even the ones it usually makes on its own, such as turning on a model.

Use the chat’s **Saved instructions** so you don’t have to write the ones you repeat. You can adjust the conversation’s profile, review the reasoning when it’s available and check the answer’s activity. Type `/` in the box to choose one without opening the whole list. If the model can’t see images, the Assistant gets the text that can be read in them.

In the box, Return sends and ⇧ Return starts a new line. You can paste images and files with ⌘V or drop them anywhere in the conversation; a very long text is attached as a file. What you leave unsent waits for you in that conversation, even after reopening Brida. If you switch conversations while a response is being written, it stops, what was written is saved and you can click **Continue**, just as when it’s cut off by the limit.

Editing a message or regenerating a response loses nothing: use the arrows, for example at “2/3”, to move between versions. The model you have selected always answers, and below each response you can see which one wrote it. Press ⌘F to search in the conversation. While the Assistant is in front, ⌘N starts a new one and ⌘⇧H opens the history. **Recent** takes you to the last eight, and the menu next to the title renames, pins, exports or deletes it. After the first response, the same model gives it a short title; if you write one, it stays. When the beginning no longer fits in the model’s context, a line tells you.

**Chat** windows keep separate conversations. Opening one doesn’t change the others.

Before the first message or with a conversation open, click **More** → **Settings for this conversation** → **Memory and personas…**. In **Memory**, save facts with **Save fact**. To delete them all, click **Delete all memory** and then **Confirm**. Turn on **Use memory in this chat** if you want that conversation to use those facts. In **Personas**, you can create a persona with a name and instructions, and choose tools or a model if you need to.

With the tools, the Assistant can also check and change what you keep in Brida: favorites and collections, aliases, projects, Studio styles and glossary, saved instructions and memory. Ask in your own words: “add this model to my favorites”, “archive the Story project”, “remember that I work nights”. Adding something doesn’t ask; before changing or deleting what you already had, or noting a fact about you, it shows you how it is and how it will be.

### Talking to the Assistant

Click **Talk** in the box to have a spoken conversation. Brida listens, answers out loud and uses the same tools, history and permissions as when you type. What you say is transcribed and answered on this Mac.

1. Click **Talk** and allow the microphone if it asks. The first time, it tells you what needs to be downloaded: the voice, the model that understands what you say if you don’t have one and, when you already have Qwen4 and your Mac has 48 GB or more, her ear. They download once and then it works offline.
2. Ask for anything. To cut in, just speak; to finish, click **End** or press Esc. While it’s listening, the band says where it is —**Getting the voice ready**, **Listening**, **Thinking** or **Speaking**— and you can see it in every section.
3. If something needs your permission, it reads it out in full and asks: approve with “yes” or “yes, do it” within the next twenty seconds, or cancel with “no” or “wait” at any time. Anything that isn’t clear by ear, such as a path, or when the conversation carries text from elsewhere, is approved on screen. For anything you ask for out loud, even if you’ve already clicked **End** or you repeat the answer, Brida also asks before stopping a job, moving files or going back to a previous version, in case it misheard you.
4. The microphone stays open for as long as the conversation lasts: if you close, minimize or hide the window, if the screen locks or turns off, the screen saver starts, the Mac goes to sleep or another person takes over, it stops listening. It also closes after five minutes without anyone speaking, if it has nothing in progress. If another app covers Brida, the conversation goes on: while the microphone is open, the menu bar says **Listening**, and one click there ends it. What you say isn’t saved as audio; the conversation stays in your history as text.

If your Mac has 48 GB of memory or more and all of SherryOmni’s pieces are there, she listens and answers: it takes about 36 GB. If something is missing or it doesn’t fit, dictation listens, the Assistant’s model answers and SherryOmni provides the voice: about 9 GB including dictation. The band says who is listening and answering. Turning on the voice doesn’t download SherryOmni’s Qwen4 on its own: if it’s there and fits, it’s used; if not, you can still talk.

## 9. Documents

In **Assistant**, choose **Documents**. Click **New collection…**, select files or folders and confirm with **Index locally**. You can also add a page with **Add page**. Name the collection if you want to organize your sources. Indexing creates a local list Brida can consult.

When indexing finishes, choose the collection and type your question. Brida consults the sources on this Mac and shows citations. Click a citation to open the source file or page. If a file fails, check the errors inside the collection.

To stop using a collection, select it and choose **Delete**. Brida tells you what will be deleted before you confirm. Each time you ask, Brida first reads whatever has changed in the collection’s folders, including new files. Web pages stay as they were when you added them.

## 10. Projects

In **Projects**, type a name and click **Create project**; you can change everything else later. A project brings together instructions, preferences, conversations, document collections and results from the Gallery. It organizes references; it doesn’t move the original files.

To start from a template, switch to **Templates** and click **Use this template**. To save your own, open a project, choose **More** → **Save as template** and confirm with **Save template**. Built-in templates can’t be edited.

When you open a project you first see what’s in it: chats, creations, documents and recipes. The name, preferences and instructions are below, in **Project settings**, with a single **Save changes** button. You can open an associated chat, consult its sources, link Gallery results or open them in **Studio**. In an associated chat you can attach **Documents** collections. They’re only consulted while that conversation is open from its project: switching conversations or leaving the project clears that context. Use **Archive** to set a project aside without deleting it. **Remove project** asks for confirmation.

## 11. Studio: generate locally

In **Studio**, choose a modality: **Image**, **Video**, **Voice**, **Music**, **Sound effects** (one short sound), **Ambience** (the sound of a place, or your own audio transformed), **Text** or **3D**. Writing usually comes first: the modality’s question sits above a box in the center, with the model and **Generate** inside it. Below there are three examples that fill the box with one click. Brida tells you if the engine or any component is missing.

The controls are under **Settings** in the box and appear on their own if something more than text is needed: a part, a LoRA, an input image, a fixed seed or a recipe’s notice. In **Music**, **Voice** and **3D** they are always visible, because there is almost always something else to choose. As you write, **Translate to English** and **Improve the text** appear next to the box without shifting the layout. In **Image**, **Ambience** and **Sound effects**, the model’s license is shown under the box.

If a modality is missing something, the same box offers **Install what’s missing**. While something is being created, the canvas shows how far along it is, with **Stop** next to it. If it doesn’t work out, the canvas says why and offers **Try again**, and what you wrote stays where it was. If you close Brida halfway through, your text is back in the box when you return.

In **Image**, you can create an image from text, use another image as input, inpaint an area or upscale an image, if the available templates and engines allow it. In video, music and 3D, the options depend on what’s installed.

### Building a 3D object from pieces

There are two ways to work in **3D**. **From an image** computes a mesh in one go. **Build from pieces** uses one of your text models:

1. Write what you want or add up to five images of the same object. If you use images, the model has to be able to see them; Brida suggests the most capable one you have, or the one already on if it’s nearly as large. iPhone photos work too. Click **Build**.
2. You watch the object grow as it’s built. Brida checks that every piece is closed, shows the result to the model so it can improve it, and keeps the best version. It takes up to five rounds or eight minutes, which you can change under **Advanced**; **Keep the best one** finishes early.
3. Turn it around in the viewer. All the versions are below it: click one to go back to it.
4. Write a change, such as “make the towers taller”, and click **Change**. The rest is kept, and the earlier object stays under **What you’ve asked for**.
5. **Save as** exports it as GLB, USDZ, OBJ, STL, 3MF, STEP or PLY, and **Open in** takes it to the 3D apps you have. GLB, USDZ, STEP and PLY carry the colors; the others only the shape. STL and 3MF come out at a printable size, about 3 to 13 cm: set the final one in your printing app.

It works best with objects made of clear parts: buildings, furniture, machines, toys. For faces, animals or fabric, start from an image. You can also ask the Assistant to do it.

The pieces are put together by Sculta, a free (GPL-3.0) program of about 6 MB that doesn’t come with Brida: the first time, Brida offers to install it and downloads it from its official release. Brida runs it from the command line, with no internet and no access beyond each job’s folder.

### Other Studio controls

The **Queue** button appears, with its count, while jobs are waiting or running, or when a generation was replaced by a newer one before you saved it. Otherwise the queue is under **More**, next to **ComfyUI workflows** and **Glossary: words to keep as they are**, where you lock the names and styles Brida leaves alone when it translates or improves the text; once you have locked words, their button appears next to the box. In the styles panel you can recover saved styles. Outputs are kept in the Gallery or for a temporary period, according to **Generations** in **Settings**.

You can find and add LoRAs, add-ons compatible with certain models, to an image or video generation, and train LoRA adapters with your own data. The **ComfyUI Inspector** (ComfyUI is a visual node environment for generation) shows the graph and the resources a workflow needs. It’s a read-only view: it doesn’t run the workflow or modify the original file.

When you generate, the box moves to the bottom and the result takes the center. The expected time and memory stay next to **Generate**: the time is how long that model took on this Mac or, if you have not used it yet, what Brida measured on one with a chip like yours; if nobody has measured it, no time is shown. **Save** and **Discard** appear above, always in view, when each creation finishes. With **Advanced** collapsed, **Recent** sits below it. To the right are the model, the aspect ratio or duration and the style; the engine, the quantization, the steps, the seed and the LoRAs are in **Advanced**, which stays the way you leave it.

### Compare and recover versions of an image

Under each image you’ll see its versions: the ones you made with the same text, the ones that came from editing it and the retouches from the Gallery.

- Click a thumbnail to see it.
- Click **Compare** to compare it with the previous one, and drag the divider. While you compare, another thumbnail changes what you compare with.
- Click **Go back to this version** to recover its text, its model, its starting image and its settings. Nothing is generated until you click **Generate**, and **Undo** gives you back what you were preparing.

When you move the pointer over a thumbnail, both buttons appear on it.

### Train a LoRA in the Studio

In **Studio**, open **Advanced**, find **LoRA** and click **Train LoRA**. Brida trains with a single recipe, **Krea 2 Raw · LoRA q8**, using the mflux trainer: the recipe sets the base model and the training parameters; you choose the dataset folder, the diffusion steps and the epochs.

Before starting, check what the training needs:

- A folder with the dataset package validated for the `krea-2-raw` profile: images with their captions, and license and provenance declared sample by sample.
- The base model `krea/Krea-2-Raw`, whose terms you have to accept first on Hugging Face: Brida downloads it with your Hugging Face account stored in the Keychain, and it takes about 35.7 GB.
- Enough space: Brida checks it first and tells you if there isn’t enough.
- The MFLUX runtime: if it isn’t installed, Brida installs it by itself when the training starts.
- The Mac’s memory: until the first run, Brida says there’s no data on this Mac because it hasn’t measured yet.

Click **Plan** for a dry run that writes nothing: Brida checks the dataset, the runtime, the space and the memory, and tells you whether it’s ready or what’s missing. With the plan ready, **Train** becomes available and starts the job in a separate, resumable process.

While training you can **Pause** (Brida interrupts the training and keeps the last valid checkpoint), **Resume** (it continues from the last verified checkpoint; at most, the step in progress is repeated, and saved work is never lost) or **Cancel** (it stops the job).

When it finishes, Brida extracts the adapter from the checkpoint, converts it to the format the Studio loads and publishes it in the LoRA library with its provenance: hash, license and origin. In **Published adapters**, click **Try in Studio** to add it to the generation’s LoRA stack.

## 12. Voice: subtypes and real time

In **Studio**, open **Voice**. Open the voice uses to see which tasks are available, which engine they need and what each one produces. If a task isn’t available, Brida explains why.

To talk or dictate live, choose **Dictation**, **Conversation** or **Hands-free**. Grant microphone access when Brida asks for it. In Dictation, speak and review the transcribed text. In Conversation, listen and answer. In Hands-free, you can interrupt an answer while you talk.

In real time, **Choose file** loads the reference voice (WAV, FLAC or MP3); the audio you want to transcribe is chosen in the transcription screen. **Cut off** interrupts the spoken answer in Hands-free, **Stop** ends the session, and **Export** saves the transcription when that option is available.

## 13. Gallery

1. Open **Gallery** and choose **Images**, **Video**, **Voice**, **Music**, **Ambience**, **Sound effects**, **3D** or **Trash**. The shortcuts ⌘⌥1 to ⌘⌥8 switch tabs.
2. In the list, filter the results and open the details to see the recipe. In **Images**, use the quick editor, create a version or compare two results. The editor keeps the original.
3. To upscale a saved image, open its editor and click **Upscale in Studio**. For video, open the editor, adjust the trim and click **Export**. **Smooth motion** creates a new video with two or four times the frames; it’s computed on this Mac and the original doesn’t change. For a video of yours, click **Smooth a video of yours** in the **Video** tab of the **Studio**: you don’t need to install any model. You can also export several results and open viewers for 3D models, meshes and *splat* files, a format for three-dimensional scenes.
4. A result’s details show which model, engine, settings and inputs it was made with, and **View source** opens the generation an input came from. **Use in Studio** recovers the recipe with its images, mask or audio, and tells you about files that are no longer there.
5. To extend a video, open its details and click **Continue video**: the Studio is prepared with the last frame as the starting point. If you add a last frame, the video is generated between the two.
6. In **Trash**, review an item before restoring or deleting it. To find an output similar to an image, open its details and choose **Find similar**.

## 14. Finding and downloading models

In **Hugging Face** or **Civitai**, find the model and open its details. Choose the version and the files you want. Check the size, the format, the compatibility and the available space. Civitai hides adult content by default: you turn it on in **Settings** → **Content**, and then you can also blur it. The details mark as **INSTALLED** each version or file Brida recognizes on this Mac.

Click **Download** or prepare the plan from the details. Review the summary and confirm the plan to start. Download plans expire after 15 minutes; if yours expires, prepare it again.

Brida verifies the downloaded files before adding them to the inventory. When it finishes, open the model’s details and click **Test** to check that it responds. In **Downloads** you can follow the progress, pause a compatible download, resume it or retry it. If a transfer is interrupted, Brida keeps the parts already verified when it can reuse them.

## 15. Discovery, favorites and comparisons

1. In **Recommended**, open a suggestion and review the model’s details.
2. In **Semantic search**, type what you want to find, choose an area and adjust the filters. The search compares the meaning of your query with the available content.
3. To find images similar to a generation, open its details in **Gallery** and choose **Find similar**.
4. In **Compare**, add up to four models, review their data or measurements and save the comparison if you want to come back to it.
5. Mark models as favorites. Open **Favorites** to filter them, create a collection and assign each model to it. To find a favorite again in its catalog, open the **More** menu and choose **Search on Hugging Face** or **Search on Civitai**.

## 16. Engines

Open **Engines** and choose what to see in the menu at the top, which starts on **Catalog**:

| View | What it’s for |
|---|---|
| **Catalog** | See engines and prepare an installation. |
| **Environments** | Review the environments some engines need to work. |
| **ComfyUI nodes** | See the add-ons that extend the ComfyUI visual generation environment. |
| **Curves** | Compare published speed measurements by model and context length. |
| **Benchmarks** | See or run performance measurements for text, image, video, voice, music, 3D, semantic search and decision. |
| **Heavy tests** | Review measurements best done when the Mac is idle. |
| **Servers** | See and control the engines’ services. |
| **What’s new** | See news about known engines and review the available options. |

**LM Studio** is a separate app: if you have it, Brida recognizes its models and measures its engine, but doesn’t install it, move its files or open it on its own.

1. To install an engine, open **Catalog**, select the engine, review what will be installed and click **Install**. Brida shows the progress and verifies the result before making it available. If the check fails, it keeps the previous version where applicable.
2. **Benchmarks** shows your last measurement. Click **Measure** to repeat it; in **Measurement options** you choose another model, another modality or how many times it’s measured. A *benchmark* measures the engine’s performance at a task. In **Curves**, select a model and up to two engines to see the published measurements. **Two users at once** appears there when there’s data; Brida doesn’t make up results that aren’t available.
3. Open **ComfyUI nodes** to see add-ons for the ComfyUI visual environment. In ComfyUI’s details, review **Apple Silicon acceleration** and confirm installing or removing it if you decide to go ahead.

New versions of the engines and their parts install by themselves unless you turn that off in **Settings** → **Automatic updates**. Brida tests each one, goes back to the previous version if it fails and never changes an engine that is working. Models are not downloaded on their own: Brida tells you and you decide on the download.

If you set up an engine’s version yourself, its page says **You set up this version yourself** and offers **Use Brida’s…**. Brida doesn’t update or change it; if you switch to Brida’s, yours isn’t deleted.

Some engines are experimental. llama.blood can be installed, but its current version can’t chat yet: it has no server and only opens Llama 3.2 1B and 3B. Its page warns above **Install** that it can’t chat yet and, under **Channel**, says it’s experimental and pinned to a commit. It’s built on this Mac with the Blood version its page pins: the toolchain is downloaded with its SHA-256, its dependencies are fetched inside the sandbox, the build runs with no network and the toolchain is deleted when it finishes. It doesn’t install by itself and its version stays pinned: Brida checks each new version once a week, will tell you when it works with your models and asks you to confirm before building and testing it.

### Removing an engine you don’t use

1. In **Catalog**, open the engine’s row and click **Uninstall**. Brida tells you how much it frees, when you last used it, which models use it and which engine each one will continue with.
2. Confirm it. Its versions and installation files are deleted. Your models, settings and measurements stay. If it’s in use, it’s removed by itself as soon as it’s free; until then you can choose **Keep it installed**. If you saved something of yours in its folder, it isn’t touched and the sheet says so.
3. The engine stays in the list as **Not installed**, with the space it would take. Nothing installs it again until you click **Install**, and when you do, each model goes back to the engine it had, unless you chose another one yourself. If a model was left without an engine, another one you install that can handle it will do too.

If a model is left without an engine, its details say so and offer to install it. The Studio does the same when the only engine for a modality is missing. Engines Brida didn’t install can’t be removed from here: the row explains why.

## 17. Engine servers

1. In **Engines**, open **Servers** and check the version, the status and the log of the service you’re interested in.
2. Adjust how the service starts from its controls. Before starting or changing it, read the status Brida shows.
3. Open **Unified local API** to see the connection address. An API is an address that lets other apps communicate with the service. By default, Brida accepts connections only from this Mac and is compatible with the OpenAI, Anthropic and Ollama formats. If you turn on starting at login, read the alert and confirm the change.
4. To use your models from other devices on your network, open **Settings** → **Local network** and turn on **Open to the local network**. Read the alert and click **Open**: Brida gives you the address and a key with **Copy key**. What is sent and received isn’t encrypted, and neither is the key, which is the same for every device: open it only on a network you trust. It stays open when the Mac restarts until you close it; when you close it, that key stops working.
5. In **Settings** → **Ports**, check the **Range for models** and change it with **Change**, or go back to the default range. Brida gives each model a free port in that range. If another program is using a manager’s port, Brida moves to a free one and updates the connected programs; if one was open, quit it and open it again.

## 18. Apps

**Apps** lists the chat and development tools that can use Brida’s models, such as Claude Code or Codex. The **Your apps** tab shows the ones you have installed first and which model each one is connected to. The rest are collapsed under “More apps”: click a row to read its details, or its **Install** button.

The first one is always OMP, for chatting and coding with your models, with no accounts or keys. Choose the model in **Connect to** and click **Open**: it opens inside Brida, in **Work**. If you don’t have it, its button installs it; the initial setup does it too. If you already had OMP, Brida uses yours and doesn’t change their settings: it only adds this Mac’s models to the ones your OMP already had. The other apps open in Tern, another terminal, if you have it, and otherwise in the macOS one. If you’d rather have OMP open outside too, choose it in **Settings** → **Terminal**.

Brida automatically connects the apps it finds and gives them a model. If you prefer another one, choose it at the top, in **Connect to**, and click **Use selected model** in its row. **Connect** does it manually. Codex, Claude Code, Hermes Agent and OpenClaw open with a separate folder and your usual one doesn’t change; in those, **Disconnect** deletes that folder, along with the conversations you had in it. In the others it removes what Brida added to their configuration. **Details** says what it does in each one. Brida doesn’t change your accounts, keys or permissions. In **Advanced: server and test** you can give a local address and test that it responds.

The **Running** tab shows the apps that are open. For OMP, **Open** opens it where you chose, with the model it’s using or, if none is loaded, with the best fit; for the others, it shows the folder with their settings. Brida doesn’t open another app just because you enter this section.

### Work with your files

In the Assistant, the model answers you and runs Brida. In **Work** it does things with the files in a folder: it organizes, fixes, writes or codes. Say what you want in your own words, choose the folder and the model, and click **Start**. If OMP is missing, that same button installs it. You can also get there from a model’s menu in **Inventory**, its details, search with ⌘K, the menu bar and, in Finder, **Services** → “Work Here with Brida”.

1. Choose the folder and the model, write what you want and click **Start**. If OMP is missing, that same button installs it.
2. Watch what it does in the terminal. When it asks for permission or has a question, the strip at the bottom tells you and **Answer** (⇧⌘U) takes you there. Leave **Ask before changing files** on if you want it to ask before touching anything.
3. If you leave, close the tab or the app: when you come back it’s where it was, and what you wrote without starting is still saved.

It asks before changing files or running anything. The folder is where it starts, not a limit. If you turn off **Ask before changing files**, it can run anything on the Mac without telling you; that’s remembered only for that folder. Whatever comes from a link, Shortcuts or the Assistant always asks and never starts by itself. If the folder has its own OMP settings, they aren’t used while asking is on, and no extensions load: they could skip the question. Brida tells you in the session. It doesn’t split the work among several agents either, because the others wouldn’t ask you.

It can use Brida too: see which models there are, start one, generate an image or a 3D model. It looks things up without bothering you, but Brida asks you on a card about anything that changes something, even if you’ve turned the option off. If nobody answers within five minutes, it isn’t done.

Each conversation is a tab. You can close the window, or Brida itself: it keeps working, and when you come back you’ll find it where it was. What you wrote without starting is still there too. The strip at the bottom says what it’s doing and for how long: waiting its turn, starting the model, reading your instructions or working on the answer. If it needs something, **Answer** takes you to it. The model starts up while you write, if it fits without turning another one off; the first answer can still take a while, because it reads all your instructions first. The ones you close stay under **Pick up where you left off**. You can switch models halfway: the conversation is kept. If one can’t be opened, **Write it again** takes you back to the start with the same text, so you can choose another folder or model. If a program stops responding, its tab doesn’t just close, because it could still be changing files: **Force quit** stops it completely and keeps the conversation.

You can drop files on the terminal, which types their paths, and paste an image with ⌘V for the model to see, if it can read images. The magnifying glass (⌘F) finds anything that has been shown in the terminal.

With the keyboard in the terminal, Tab and Esc belong to the program. ⌃Tab moves out to the buttons; ⌘T starts another session, ⇧⌘W closes the tab, ⇧⌘[ and ⇧⌘] switch between them and ⇧⌘U goes to the one waiting for you. On keyboards without those keys, macOS uses others: the **Work** menu shows which. If you turn on notifications in **Settings**, macOS tells you when it’s done or needs you.

### Tasks: several at once

In **Work**, the **Tasks** tab gathers what you’ve asked for. Each task works in a copy of your folder: the original doesn’t change until you look at what it has done and decide. If you ask for something in a folder where work is already going on, Brida offers **Do it in a copy** or **Wait until it’s done**; if you prefer it earlier, the folder’s menu lets you choose **In a copy** or **Work in the folder itself**.

1. Open **Work** → **Tasks** and click **New** (⌘T). Write what you want, choose the folder and the model, and click the button to start, which says **Start** or **Add to the queue** depending on whether another task is running. At the top you can read whether it starts right away or what it’s waiting for. Under **More** you’ll find **Check it when done**, **Read by**, the **Tests: the project’s command** field (to change the command used to run the tests), the **Time limit** and **Read my OMP instructions**.
2. If you want it to go after another one, choose which task it follows and, if it applies, tick **Go on by itself**: it starts as soon as the previous one finishes well, from what it left done and without touching your folder. If you don’t tick it, it waits until you bring the previous one to your folder.
3. Follow the tasks under **Waiting for you**, **In progress**, **Next** and **Finished**. Each row says in one sentence what’s happening —such as **It asks for permission**, **It wants the internet** or **Ready to review**— and the last thing its program did: what it reads, changes or runs. It carries the button that’s due: **Answer**, **Review**, **View** or **Continue**, among others; the row’s menu has **Stop** and the other actions. If a task asks for internet, Brida asks by domain before letting it out: you can answer **Don’t allow**, **Allow for this task** or **Allow for the whole project**; if you don’t answer, it’s told no.
4. When it finishes, Brida runs the project’s tests in a separate copy and another model reviews the changes or, if it doesn’t fit alongside, the same model in another conversation; anything important goes back to the task to be fixed. On its page you see **What it did, step by step** without opening the terminal, the **Saves**, the memory it uses, the time and the tokens, and you can go back to one of them.
5. When it’s **Ready to review**, click **See the changes** (⇧⌘D). Files come one after another, with the list on one side to jump to any of them (N and P go to the next and the previous one); if you’d rather see them one at a time, turn off **All in one** (T). Choose **Side by side** or **Unified**, search the code with ⌘F, mark what you’ve already read as **Viewed**, comment on a line with **Comment** and send all the comments together with **Ask for fixes…**. Under **Warnings and comments** → **Check before accepting** you see what runs by itself, possible keys, links that leave the folder and invisible characters.
6. Click **Bring to my folder** only once you’ve seen it. If it clashes with your changes, it touches nothing and says so. If it brings them, **Undo** puts your folder back as it was, except what you changed afterwards. **Discard** stops the task and keeps what it did for 30 days under **Finished**, where you can **Restore** it; if there are unsaved files, it tells you which ones would be lost. **Task copies** says how much they take and lets you delete them right away; discarded ones are removed after 30 days and, for those already brought, their files are removed after 30 days —if there are no unsaved changes and they aren’t in use— and the saves are removed 30 days later.
7. To clear the ones you no longer want under **Finished**, use **Remove from list** (⌫) or **Remove all from list**. Nothing is deleted, neither what you brought to your folder nor the copy, and if the copy still has something you haven’t brought over, it tells you first. You can **Undo** it for a day.

### Working with Claude Code or Codex

If you already have Claude Code or Codex installed and signed in, you can choose them in **Work** instead of a model on this Mac, for a task or to work in the folder itself.

1. Both appear in the menu where you choose the model, after your models. One that isn’t signed in is shown but can’t be chosen: sign in to it first, because Brida doesn’t do it for you. By default you work with OMP and a model on this Mac.
2. Brida launches the app as you have it, without modifying it: it doesn’t read or copy your credentials, switch accounts or sit in the middle of how it’s used. It only asks it, for that session, to report when it works, asks for permission or finishes. That work goes online with your account and uses your plan, and you can read so before it starts.
3. A task with them only starts when you ask. To also let it start from the queue, follow another task or fix what the review finds, turn on the permission shown when you create it and on its page. It applies to all tasks with that app and you turn it off in the same place: the one in progress finishes its turn and no more start.
4. When it opens in a new copy, the app may ask whether you trust the folder. Answer it in its terminal; Brida doesn’t do it for you.
5. If your account runs out of usage, the task says so in the app’s own words and its other tasks wait. Once you have more, click **Continue**: it goes on with the same conversation. From the task’s menu you can also hand it to another app or to a model on this Mac, which gets the request and goes on from the changes already made.
6. Everything else works like OMP: separate copy, status, tests, review by a model on this Mac, reviewing the changes and **Bring to my folder**. They don’t run in Brida’s sandbox but in their own, and the task page says what it protects and what it doesn’t.

### Splitting a request

In a copy, **Split it…** asks a model on this Mac to divide what you’ve written into tasks, six at most. It looks at the project without changing anything and proposes a name, request, order and files for each one. Change anything you like, choose who does each one and click **Create the tasks**: none are created until then.

Tasks in the same folder can tell each other things, such as that one renamed something both use. The other reads it when its next turn starts, as information and not as an order from you, and you see it on its page, under **With the other tasks**.

Changes already in a project’s folder can be reviewed the same way, from **Projects**.

## 19. Activity and Usage

1. Open **Activity**. Each row says what happened, to what and how it ended; expand it to read what the program that did it wrote down.
2. To see the alerts, expand **Other data** and click **Open** in the **Alerts** panel. You can also open them from the menu bar.
3. To revert a compatible action, use **Edit** → **Undo**. Use **Redo** to apply it again.
4. Open **Usage** and choose a period, from today to the last 90 days. You’ll see how many requests you and your apps have made, how long models take to start answering and how fast they write, on which days and at what times they work, which ones you use most and what you’ve created in the Studio. **Save these figures** exports them as CSV or JSON; they never include what you wrote or the answers you got. To see what you would have spent on a paid service, choose which one to compare with; until you do, no figure is shown.

## 20. Storage

In **Settings** → **Storage**, review the **Main disk**, the connected disks and what’s assigned to each one. Click **Change the main disk** to choose another main disk and review the copy plan. **Everything on** takes all the libraries to the same disk. In **Split by type of content** you choose a disk for each one, and **Distribute by space** does it for you among the available ones. The **Protect the Mac’s internal disk** switch controls whether Brida can use the internal disk for data.

In **Getting started**, **Change folder…** asks where you want to keep your models and shows the disks that work, with the space left on each. In **Settings**, libraries are assigned by disk and type of content, not by folder. The **Storage** section shows how much room is left, what you can free and, under **What takes up the disk**, a map: click a block to see what’s inside, model by model. Folders and files, one by one, are under **More details**.

You can keep models, caches and generations on the internal disk, on an external one or on a network volume. Engines are programs: install them only on internal or external disks connected to this Mac. The internal disk can always hold an engine, even if **Protect the Mac’s internal disk** is on for data. Engines are never installed on the network.

When you change the main disk you can move your models or start empty. If you start empty, the models and engines you already had stay where they are and Brida keeps using them while that disk is connected; new things are saved on the chosen disk.

### Optimize space

**Storage** first shows what you can free, from largest to smallest: models and engines you don’t use, previous versions, installation files, repeated copies and saved conversations. Files from the same model share one line; open it to see them one by one. Each line says what it is, what’s lost and how to get it back. Select the ones you want, click the free button and confirm. When it finishes, Brida tells you what was really freed, measured on the disk. It deletes nothing from that list without you.

An engine appears here if it’s been installed for more than 30 days, you haven’t used it in that time and it isn’t running. If you select several, the confirmation takes into account what happens when they’re all removed.

Sizes count files that share space only once, so a line can take less than in the Finder.

### Conversations saved on disk

Some engines save what a model has already read so they can answer sooner. They aren’t your chats: deleting them only makes the next answer take longer. **Conversations saved on disk** shows what each model takes and the limit for all of them. In **Automatic** it’s at most 5% of the disk and always leaves 100 GB free. A change of limit applies the next time each model starts. If a model gets no space, because others were used more recently or because you chose not to save, what it had stored is deleted once it’s off. **Empty** waits for the model to turn off. If you set a limit in a model’s settings, Brida respects it. If another program uses the same engine, its data is listed separately and Brida doesn’t delete it on its own.

### Deleted files that still take up space

If a program keeps more than 10 GB of already deleted files open, **Storage** names it and says what to do. Brida doesn’t close programs for you.

If a data volume is disconnected, Brida keeps the assignment and stops writing to that destination. It doesn’t switch to the internal disk on its own. When the volume is connected again, Brida can go back to using it.

## 21. Accounts

In **Accounts**, connect Hugging Face or Civitai to download the models that need an account: paste its access key, which those sites call a *token*, and click **Connect**. Brida stores it in the macOS Keychain. To remove it, open **More** and choose **Disconnect**.

## 22. Settings

1. In **Settings**, type a topic in **Search Settings**. Open the result to go to that panel.
2. Use this table to choose the panel:

| Panel | What it’s for |
|---|---|
| **Style** | Choose from 15 styles and try them by hovering; **Brida** also has six colors. Adjust the glass, icons, titles, text, background art, density and motion separately, save your own combinations or click **Surprise me**. Undo with ⌘Z. |
| **Dock icon** | Choose the icon shown in the Dock. |
| **Language** | Choose the language used for Brida text and formats. |
| **Text size** | Choose from five text sizes, from the standard one to one that is half as big again. It applies to Brida, the menu bar and the widget. |
| **Motion** | Choose how much Brida moves: same as macOS, full or reduced. |
| **Background and pointer marker** | Choose the background and turn the sidebar’s pointer marker on or off. |
| **Content** | Decide whether Civitai shows adult content and whether its thumbnails are blurred. |
| **Generations** | Choose between keeping outputs temporarily or in the Gallery. |
| **How long models stay on** | Set how long each model stays loaded. |
| **Performance profile** | Review the performance plan available for the local service. |
| **Cache** | See and limit the saved thumbnails; you can also purge the least used ones. |
| **Storage** | Change the main disk, review the disks and assign libraries by disk. |
| **Alerts** | Choose which notifications you receive. |
| **Spotlight** | Control which Brida information appears in macOS search. |
| **Automatic updates** | Set up updates of compatible engines and components. |
| **Update Brida** | Choose whether Brida updates itself, see which version you have or install the new one now. |
| **Interface sounds** | Turn Brida’s sounds on or off. |
| **Background tasks** | Decide whether Brida works with its window closed, and prepare to uninstall by removing the tasks and services it added to macOS. |
| **New conversations** | Choose whether the Assistant starts with Brida’s tools or just chatting. |
| **Mac control** | Review the permissions and the component for the Assistant to operate another app for you, and stop an open session. |
| **Safe mode** | Prevent Brida from loading engines or starting new tasks. |
| **Recovery after a crash** | See which tasks were recovered when Brida reopened. |
| **Terminal** | Choose where OMP opens: inside Brida, in Tern or in the macOS terminal. Tern can be installed from here if it’s missing. |
| **Ports** | See and change the port range for models, or go back to the default range. |
| **Local network** | Open or close access to your models from other devices on your network and copy the key. |
| **Figures for Prometheus** | Control the local export of metrics for monitoring tools. |
| **Privacy** | Open the **Privacy center** sheet, where you review Brida’s network connections and the data kept on this Mac. |
| **Connected accounts** | See the connected accounts and their references. |
| **Manual** | Open Brida’s manual. |
| **Shortcuts** | See or change the keyboard combinations. |
| **About** | See Brida’s information. |
| **Reset Brida** | Review and confirm resetting the settings. |
| **First run** | Choose which disk models go on with **Where to keep models…** or go through the tour again with **Getting started…**. |
| **Backup** | Export or import packages and prepare the migration to another Mac. |

Click **Open the Brida manual** in the **Manual** panel to read the help. In **Shortcuts**, click **Change shortcuts…** to edit combinations.

### Styles and icons

1. Open **Settings** → **Style**, hover over a style to try it across the whole window and click to keep it. Light or dark follows macOS.
2. Adjust the **Pieces** separately: **Glass**, **Icons**, **Titles**, **Text**, **Background art**, **Density** and **Motion**. **Use the style’s own** restores those of the chosen style.
3. To save your combination, click **Save this style**, type the **Style name** and click **Save**. You’ll find it in **Your styles**.
4. Click **Surprise me** to let Brida choose another style with pieces that go with it; undo with ⌘Z.
5. For the Dock icon, open **Settings** → **Dock icon** and choose the one you prefer. **Match the style** changes it when you change styles.

## 23. Backup and reset

### Saving and restoring a backup

1. Open **Settings** → **Backup** and click **Save backup…**, **Restore backup…** or **Migrate to another Mac…**. From the **File** menu you also have **Save backup…** and **Restore backup…**.
2. Choose which preferences and information to include, and save or open the package.
3. When restoring, review the summary on screen and confirm only if you want to apply those changes.
4. Accounts don’t travel in the backup: after importing it, link the ones you need again from **Accounts**.

Conversations are saved in full: the history, the text Brida read from documents, tags, comparisons, chat settings, their persona and their memory. For images, only the name is saved. The Gallery, projects, Studio styles and glossary, saved instructions, model aliases and the models themselves aren’t included. Model profiles for a model that isn’t on this Mac yet wait and are applied when you open Brida with it installed. Model recipes are kept for reference and don’t change your models.

A backup made with this version can’t be opened by an earlier Brida, which will tell you so. Older backups can still be restored.

Account credentials aren’t included in the backup. If any text contains an access key Brida recognizes, the backup masks it and tells you. After importing it, link the accounts you need again from **Accounts**. Before resetting Brida, read the summary on screen and confirm only if you want to apply those changes.

## 24. Menu bar and widget

Brida’s icon in the macOS menu bar opens a panel. In it you see how much memory the models use, how much the whole Mac uses and whether that’s fine, how it has gone over the last hour, which models are loaded, the three other apps using the most memory and up to five alerts to resolve. Each alert’s button takes you to what fixes it.

For each loaded model you can **Unload from memory** or **Keep loaded**. Its three-dot menu opens **Work** with it. If you chose another terminal in Settings, it opens in OMP there; if OMP is missing, it takes you to **Apps** to install it. If an app is using it, Brida tells you which one and asks before interrupting it. Click the Mac line to see what it means and how much has been moved to disk. Everything else is under **More**: engines and programs, storage, what’s new and recent activity. Click a part to expand it, or hold Option while clicking to open or close them all. In **Engines and programs** you can change a model’s port.

The two buttons at the bottom right open **Add models**, with what Brida recommends for this Mac, and **Engines and maintenance**, with the version you use of each engine and how it’s doing. If you need to ask for help, **Copy diagnostics** copies their technical details, without paths or keys.

If Brida has prepared a fix, read the alert and click **Review in Brida** to see what it will change. From the menu bar you can only review it; nothing is repaired there.

The panel has two tabs, **Models** and **Utilities**, and opens on the last one you used. Utilities are off to begin with. The first time you choose which ones you want; later, in **Choose Utilities** you can reorder them, hide the ones you don’t want to see and turn the rest on or off. If one needs a macOS permission, it tells you why before asking. When you turn it off, it stops and what it stored is deleted, except the videos you recorded, which stay in their folder. You can also get to them from Brida: search for one by its name, or by what it does, with ⌘K or in **Settings**. If it’s off, the list opens with it highlighted.

### Menu bar utilities

1. Open **BridaBarra**, choose the **Utilities** tab and click **Choose Utilities**. Utilities are off to begin with.
2. Tick the ones you want to see, reorder them and turn each one on. If one needs a macOS permission, it tells you why before asking.
3. To open one straight from Brida, search for it by name or by what it does with ⌘K or in **Settings**. If it’s off, the list opens with it highlighted.
4. To turn a utility off, untick it in **Choose Utilities**: it stops and what it stored is deleted.

- **Clipboard.** Keeps the text, links, images and files you copy so you can use them again. Type to search, choose with the arrow keys and press Return to copy it again; with Shift, without formatting. ⌘1 to ⌘9 copy the first ones, ⌘P pins the chosen one and ⌘⌫ deletes it. ⌃⌘V opens it from any app. You can exclude an app from its three-dot menu or in **Settings**. In **Settings** you also decide how many copies to keep, for how long and whether they’re pasted right away. It doesn’t keep anything marked as secret, copied in the most common password apps, or sent from your iPhone. A password copied in the browser, including from your manager’s extension, may not be marked: pause the history or exclude the browser.
- **Keep Awake.** Your Mac stays awake for as long as you choose, until an app quits or until you stop it. On a laptop it stops by itself below 20% battery. With the lid closed it only works with power and an external display.
- **System Monitor.** CPU, GPU, memory, network and disk, now and over the last hour, and the five apps using the most CPU, memory or energy. Each app’s percentage is of the whole CPU, not of one core as in Activity Monitor, and its energy is the CPU’s only. It doesn’t include macOS processes that aren’t yours.
- **Windows.** Maximizes the window you’re in without creating another space, or moves it to a half, a corner, the center or the other display. Do it from the panel or with shortcuts: ⌃⌥ and the arrow keys for halves, ⌃⌥↩ to maximize, ⌃⌥U, I, J and K for corners and ⌃⌥⌫ to put it back. Choosing the same place again also puts it back. In **Change Shortcuts** you can change or remove them. If you use VoiceOver none are set, because ⌃⌥ is its modifier.
- **Quit with Last Window.** The apps you choose quit when you close their last window. If something isn’t saved, the app asks you. If it has windows in another space, it stays open.
- **Sound.** Your Mac’s volume, where sound plays, which microphone is used and the volume of each app playing sound, from 0 to 150%. The first time you change an app’s volume, macOS asks for permission for system audio. Until it has it, the app sounds as usual.
- **Brightness.** Dims each display, or all of them at once, down to 20%. On Apple displays it also raises and lowers the real brightness, like the keys on your keyboard, and you can give it a shortcut; for that it asks for permission to control other apps. On other displays macOS only allows dimming. When you turn it off or close the menu bar app, each display goes back to how it was.
- **Text from Screen.** Click **Read area** and mark the part you want with the mouse: its text is copied, and so are QR codes. Esc cancels. It needs the Screen Recording permission.
- **Color Picker.** Click **Pick color** and then a point on the screen: it’s copied as HEX, RGB, HSL or OKLCH, and the last 12 stay at hand. If the color doesn’t fit in sRGB, it tells you that HEX, RGB and HSL are approximate.
- **Cleanup.** Finds caches, logs, leftovers from apps you no longer have, build folders and installers, and tells you how much each one takes. What gets created again on its own comes checked; you check the rest. Nothing is deleted for good: it goes to the Trash, and the space is freed when you empty it. Anything in use stays, and so do the memory of your Claude Code projects and build folders with a repository, a video or a document inside. You can look at anything that isn’t checked in Finder first, with the button on its row. The eye stops offering it. Models and engines are cleaned up in **Storage**, in Brida.
- **Uninstall Apps.** Choose an app and you see everything it left: settings, caches and login items. What belongs to it comes checked, unless there may be things of yours inside (documents, photos, projects or models) or you have another copy of the app; what only shares its name doesn’t. If it’s open, quit it first with the button. App Store apps may need your password: if so, drag the app to the Trash from Finder.
- **Disks.** How much is left on each disk, which folders take the most, and ejecting external ones. Open a folder to see what’s inside. Its three-dot menu shows it in Finder or moves it to the Trash. If there are Git repositories or photo, music or video libraries inside, it tells you first. Nothing is moved from a network disk: other people may be using it.
- **Screen Recording.** Press **Choose and record** and pick a screen, a window or an app in the macOS picker; with **Just an area**, then mark the part you want. It can include the Mac’s sound, your microphone and clicks. While recording, a red dot with the time stays in the menu bar: click it to stop. Videos are saved in Movies › Brida, or wherever you choose.
- **Update Apps.** Press **Check for updates** to see what’s new for whatever you installed with Homebrew. Before installing, Brida shows everything that changes, including the programs Homebrew brings along, and how much it downloads. Anything that needs an administrator isn’t installed from here: its installer is downloaded for you to follow. If you turn the utility off halfway, the one being installed finishes and the rest don’t start. App Store apps update in the App Store.
- **Ports.** Shows which program in your account listens on each TCP port, and whether it does so only on this Mac or on your networks too. **Open** opens it in the browser; **Quit** asks it to quit, never by force, and tells you if it’s still running. Brida’s and macOS’s own can’t be quit.
- **Mac Alerts.** When disk space runs low, memory is tight, the Mac gets hot or the battery is low, an alert appears next to the Brida icon. Click it to see what to do. It doesn’t nag: it only returns if things get worse or it happens again after an hour.

**Cleanup**, **Uninstall Apps** and **Disks** work without permissions. With **Full Disk Access**, which is optional, they also reach the folders macOS protects.

Brida’s widget comes in three sizes and follows the style you’ve chosen. It shows the loaded models, the memory, what’s downloading and the latest thing you created. With Brida closed it says when the information is from; open Brida to bring it up to date.

## 25. System integration

Brida includes eleven actions for **Shortcuts**: **Brida status**, **Load or unload a model**, **Run benchmark** (measure performance), **Open section**, **Open model**, **New chat**, **Work with a model**, **Generate an image**, **Pause downloads**, **Resume downloads** and **Memory status**. **Load or unload a model** checks whether the model fits in the available memory and opens its details. It never loads the model on its own: if it doesn’t fit, it opens the details anyway and explains why. macOS only shows these actions if your copy of Brida is signed with an Apple certificate; without one, results may also be missing in Spotlight, which you turn on in its **Settings** panel.

`brida://` links can open a section, a model’s details, a search, a LoRA, a generation, a conversation or a Brida action. For example, `brida://seccion/motores` opens **Engines** and `brida://modelo/<id>` opens that model’s details in **Inventory**. The app only accepts the destinations on its list and rejects the rest. `brida://trabajar` leaves a request written in **Work** for you to start. A link navigates to the given view: it never changes data or starts jobs by itself.

## 26. Privacy and data

| Information | What Brida does |
|---|---|
| Conversations with a local model | Sends the message to the chosen local model to get an answer. |
| Documents | Processes the sources on this Mac and keeps the index locally. Citations open the source file or page. |
| Semantic search | Compares the meaning of your query with the available local index. Brida keeps it up to date by itself when the Mac is idle; **Update now** does it right away. In **Single index status**, **Delete index…** empties it without touching your files. |
| Similar image search | Searches your own generations. |
| Real-time voice | The voice conversation is processed on this Mac. |
| Assistant voice | Listens and answers on this Mac; the sound isn’t saved to disk and the conversation stays in your history as text. The voice and, if missing, the dictation model are downloaded once from Hugging Face; if you already have Qwen4 and your Mac has 48 GB or more, her ear is downloaded too. |
| **Work** tasks | Each task works in a copy kept inside Brida’s data folder. Your folder doesn’t change until you click **Bring to my folder**; discarded ones are removed after 30 days and, for those already brought, their files are removed after 30 days and the saves are removed 30 days later. Internet is closed except for the domains you allow. **Activity** records each task’s title and what was allowed, what was brought and what was discarded, not the conversation. |
| Working with Claude Code or Codex | If you use them, the work goes online with your account and its provider handles it; Brida doesn’t sign in or read your credentials. For each task it keeps the request, the summary and questions the app sends it, and the messages between tasks. |
| Engines built on this Mac | When you install llama.blood, Brida downloads the Blood toolchain from GitHub and the dependencies its project pins, checks their checksum and deletes the toolchain when it finishes; the build runs with no network. |
| History and favorites | Brida keeps them on this Mac. You can include conversations and favorites in a backup if you select those sections. |
| Search and download | Connects to Hugging Face or Civitai when you search, view details or download a file. |
| Saved X posts | When you import your bookmarks, Brida’s browser goes through your X bookmarks page with your session; it only reads. After that it adds new ones every 6 hours, and opens posts it only has a link for to read their text. While the X browser is on screen and Brida is in front, it checks whether what you copy is a post link. You can turn these off in the section’s menu or in the browser itself. Brida requests thumbnails from `pbs.twimg.com` without cookies or a session, and the text model you have running on this Mac summarizes what you save; Brida doesn’t start a model for this or follow `t.co` links. |
| Internet in chat | Off by default. If you check **Internet**, the text of your question, and of the previous one if yours is very short and that one was searched too, is sent to DuckDuckGo or, if it doesn’t answer, to Exa (exa.ai), Parallel or Wikipedia, and depending on the subject to GitHub, Hugging Face, Hacker News, Stack Overflow or arXiv. If they say little, the first pages found are opened. If you paste a link, only that page is opened. |
| Accounts | Stores the credentials in the macOS Keychain. Backups don’t include tokens or keys. |
| Backups | Include only the sections you choose. They don’t contain models or your accounts’ keys. |
| Unified local API | Accepts connections only from this Mac. If you open **Local network** in **Settings**, other devices on your network can use your models with the address and key Brida gives you, unencrypted, until you close it. |
| Prometheus | If you turn on **Save the figures to a file**, Brida saves them in a local file. It doesn’t open a network port. |
| System notifications | Don’t include what you write or data from the models. |
| Generation files | Are kept in the chosen folders, according to the retention preference. |

Brida asks for access to the microphone, to control other apps and to record the screen only when a feature needs it. Check **Settings** → **Privacy** and **Settings** → **Spotlight** for the available controls.

## 27. Installing Brida or going back to a previous version

Download the `.dmg` file from the project’s releases on GitHub, open it and drag **Brida** to the Applications folder. The installation guide, on the same site, explains how to check the download, what to do if macOS blocks the first launch and how to uninstall completely.

### Updates

1. Leave **Update Brida automatically** on in **Settings** → **Update Brida**: Brida looks for the new version and installs it once you stop using it.
2. If you’d rather decide yourself, turn it off. There, click **Prepare the new version**, and then **Install and reopen**.
3. **Check now** looks right away; **Update now** doesn’t wait for you to stop using Brida. **Postpone one week**, **Offer the version again** and **Discard the copy** control the offered version.
4. Engines and their parts update themselves, unless you turn it off in **Settings** → **Automatic updates**. A version that won’t start reverts on its own.

A copy of Brida downloaded from the project updates itself. It looks for new versions when it opens and once a day, downloads them in the background, checks that the project signed them and installs them once you haven’t used Brida for ten minutes, or after you close it. If it was open, it closes and opens again where it was. It never does this while a reply, a download, a creation, a training, a measurement, an installation or a dialog is under way, while you’re talking to the Assistant, while audio or video from your Studio or Gallery is playing, or while you’re in the middle of writing something. It doesn’t download with Low Data Mode, a low battery or little disk space either: **Settings** → **Update Brida** tells you what it’s waiting for.

Afterwards, a line in the window says so and **What’s new** shows you what changed. It’s also listed in **Activity**. If macOS withdrew a permission when the version changed, the same line offers **Renew permissions**.

If you’d rather decide yourself, turn off **Update Brida automatically** in that panel. Brida will tell you there about each version: click **Prepare the new version** to download and check it, and then **Install and reopen**. **Postpone one week** waits; **Offer the version again** stops waiting, and **Discard the copy** doesn’t install it. **Check now** looks right away, and **Update now** doesn’t wait for you to stop using Brida.

A copy you built yourself doesn’t update or check for updates, because it doesn’t know where its versions are published: the panel marks it as **Built on this Mac**.

The app, its internal service and its MCP server update together. The previous version is kept whole until the new one opens and works. If it doesn’t, Brida rolls back to the previous one, tells you and doesn’t try that version again; a power outage halfway through won’t leave you without Brida either. If you need a specific version, download it from the project’s releases.

## 28. Troubleshooting

| Problem | What you can do |
|---|---|
| A model doesn’t appear in Inventory | Open **Inventory** and wait for the reading to finish. Check that the chosen folder is connected and that Brida has permission to read it. |
| You can’t load a model | Open its details and check the engine, the available memory and Brida’s message. Close other models or choose a smaller one if there isn’t enough memory. |
| The download doesn’t progress or fails | Open **Downloads**. If **Retry** appears, use it. If the plan expired, prepare the download again from the model’s details. |
| The downloaded model doesn’t appear | Wait for the verification to finish. If it still doesn’t appear, open **Downloads** and check the job’s message before trying again. |
| You can’t create a certain type of content | Open **Engines** and check that an engine is installed for that modality. Brida shows what’s missing. |
| A generation was interrupted | Check the Studio’s **Queue**, **Downloads** and **Activity**. See whether Brida offers to recover the draft or retry the job. |
| You can’t find a setting | Type a word in **Search Settings**. You can also use **Search Brida** with ⌘K. |
| The external or network volume doesn’t appear | Connect the volume and open the storage panel again. Brida keeps the chosen folder and uses it when the volume is available again. |
| The local API doesn’t respond | In **Engines** → **Servers**, check that **Unified local API** is running. The other app must connect from this same Mac, unless you opened **Local network** in **Settings**. |
| Brida opens in Safe mode | Turn off **Safe mode** in **Settings** and open the task again. If a launch option turned it on, open Brida without that option. |
| The menu bar icon doesn’t appear | Open Brida from the Finder. If it’s only missing at login, check what **Open the menu bar helper at login** says in **Settings** → **Background tasks**. |
| The Assistant says “I can’t hear you” or “Switching microphone” | When you plug in or remove a headset, Brida opens whichever microphone is left on its own and the conversation goes on. If no sound arrives, check whether it’s muted or choose another one in System Settings › Sound. If it can’t open any, it says so and you can click **Try again**. |
| The Assistant’s voice doesn’t start | Allow the microphone when it asks; if the voice or the dictation model is missing, Brida says what needs downloading. On a Mac with less than 48 GB or if SherryOmni’s Qwen4 is missing, dictation and your model are used. |
| A task doesn’t make it to your folder | Check whether it clashes with your changes in the folder: Brida touches nothing and says so. If it has stopped, click **Continue**; if it’s waiting for you, click **Answer**. |
| A task with Claude Code or Codex doesn’t start | Check in its terminal whether it’s asking you something, such as whether you trust the folder. If not, check that the app is installed and signed in; Brida doesn’t sign in for you. |

If an error persists, copy the message Brida shows and check the **Activity** log. Don’t share tokens or credentials when asking for help.

To check the system, open **Assistant** → **Analyze a model** → **Diagnosis** and click **Check everything**. If there are findings, click **Fix** on the one you want. In the **Fix with the Assistant** sheet, review the diagnosis and the plan; click **Confirm** only if you accept the changes. Afterwards you can click **Undo** if you want to revert the repair and the app offers that option.

## 29. Action reference

Use this table to find where each task is done. The names in bold match the app.

| You want to… | Open… | Next step |
|---|---|---|
| Check which models you have | **Inventory** | Open the model’s details. |
| Load or test a model | **Inventory** | Click **Load** or **Test**. |
| Find a model | **Hugging Face** or **Civitai** | Open its details and check the files. |
| Follow a transfer | **Downloads** | Open the job and check its status. |
| Chat, with or without images | **Assistant** → **Chat** | Type a question and attach an image. |
| Ask your files | **Assistant** → **Documents** | Choose a collection or create one with **New collection…**. |
| Have a model work with your files | **Work** | Choose the folder, say what you want and click **Start**. |
| Ask for several tasks at once | **Work** → **Tasks** | Click **New**. |
| Review a task’s changes | **Work** | Open the task and click **See the changes**. |
| Talk to the Assistant out loud | **Assistant** → **Chat** | Click **Talk** in the box. |
| Work with Claude Code or Codex | **Work** | Choose it in the model menu, after your models. |
| Split a request into several tasks | **Work** | In a copy, click **Split it…**. |
| Generate content | **Studio** | Choose a modality and describe what you want. |
| Build a 3D object | **Studio** → **3D** | Choose **Build from pieces** and describe the object. |
| Go back to a generation | **Gallery** | Choose the type of result or **Trash**. |
| Check the apps connected to your models | **Apps** | Open **Your apps** or **Running**. |
| Free up space | **Storage** | Select what you don’t need in **Optimize space**. |
| Change the main disk or distribute libraries | **Settings** → **Storage** | Use **Change the main disk** or **Distribute by space**. |
| Adjust a model | **Profiles** | Select it and save the profile. |
| Check what happened | **Activity** | Open the action and read the message. |
| Change a preference | **Settings** | Use **Search Settings**. |
| Look up a shortcut | **Help** → **Keyboard shortcuts** | Find the action in the list. |
