// Invoke the same queue callback as the guest CoreFoundation pump. The
// standalone framework probe has no NSApplication.run event loop.
extern void _dispatch_main_queue_callback_4CF(void *);
void drain_main_queue(void) { _dispatch_main_queue_callback_4CF((void*)0); }
