// The plugin probe's plugin: a command that types into the terminal, a
// handler for finished commands, a timer, and storage.
libertty.command("Say Hello", () => {
  libertty.send("echo plugin-said-" + "hi\n");
  libertty.storage.set("count", (libertty.storage.get("count") || 0) + 1);
});
libertty.on("commandFinished", (e) => console.log("finished: " + e.command));
setTimeout(() => console.log("timer fired"), 50);
const session = libertty.call("list").sessions[0];
const { tab } = libertty.call("tabInspect", { id: session.id });
if (tab.focused === session.id) console.log("plugin inspected its tab");
try { libertty.call("send", { id: session.id, text: false }); }
catch (error) { console.log(error.message); }
