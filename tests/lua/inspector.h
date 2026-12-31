// Offscreen AppKit widget tree inspector, PNG renderer, and NSTextView editor
// for Lightroom Classic AgUI / LrView dialog sections.
#import <AppKit/AppKit.h>

typedef struct lua_State lua_State;
extern id AgLua_toCObject(lua_State *, int);
extern id AgLua_toValue(lua_State *, int);
extern NSView *AgUI_NSViewFromViewValue(id);
extern const char *lua_tolstring(lua_State *, int, size_t *);
extern int lua_toboolean(lua_State *, int);
extern void lua_pushcclosure(lua_State *, int (*)(lua_State *), int);
extern void lua_setfield(lua_State *, int, const char *);

@interface OffscreenCanvas : NSView
@end
@implementation OffscreenCanvas
- (void)drawRect:(NSRect)rect {
  [[NSColor colorWithCalibratedWhite:0.93 alpha:1.0] setFill];
  NSRectFill(rect);
}
@end

static NSMutableArray<NSWindow *> *gOffscreenWindows;

static NSView *ResolveLuaView(lua_State *L) {
  id obj = AgLua_toCObject(L, 1);
  if (!obj) obj = AgUI_NSViewFromViewValue(AgLua_toValue(L, 1));
  return [obj isKindOfClass:[NSView class]] ? obj : nil;
}

static NSDictionary *InspectNSView(NSView *v) {
  NSMutableDictionary *d = [@{
    @"class" : NSStringFromClass(v.class),
    @"x" : @(NSMinX(v.frame)),
    @"y" : @(NSMinY(v.frame)),
    @"width" : @(NSWidth(v.frame)),
    @"height" : @(NSHeight(v.frame)),
    @"frame" : NSStringFromRect(v.frame),
    @"hidden" : @(v.hidden),
    @"hiddenAncestor" : @(v.hiddenOrHasHiddenAncestor),
  } mutableCopy];
  if ([v isKindOfClass:[NSControl class]]) {
    NSControl *c = (NSControl *)v;
    d[@"enabled"] = @(c.enabled);
    d[@"value"] = c.stringValue ?: @"";
    d[@"cellSize"] = NSStringFromSize(c.cell.cellSize);
  }
  if ([v isKindOfClass:[NSButton class]]) {
    d[@"title"] = [(NSButton *)v title] ?: @"";
    d[@"state"] = @([(NSButton *)v state]);
  }
  if ([v isKindOfClass:[NSTextField class]]) {
    d[@"editable"] = @([(NSTextField *)v isEditable]);
    d[@"text"] = [(NSTextField *)v stringValue] ?: @"";
  }
  if ([v isKindOfClass:[NSPopUpButton class]]) {
    d[@"items"] = [(NSPopUpButton *)v itemTitles] ?: @[];
    d[@"selected"] = [(NSPopUpButton *)v titleOfSelectedItem] ?: @"";
  }
  NSMutableArray *children = [NSMutableArray array];
  for (NSView *sub in v.subviews) [children addObject:InspectNSView(sub)];
  d[@"children"] = children;
  return d;
}

static int LuaCaptureOffscreenView(lua_State *L) {
  NSView *v = ResolveLuaView(L);
  if (!v) return 0;
  NSString *base = [NSString stringWithUTF8String:lua_tolstring(L, 2, NULL)];
  [[NSFileManager defaultManager]
      createDirectoryAtPath:[base stringByDeletingLastPathComponent]
      withIntermediateDirectories:YES
                       attributes:nil
                            error:nil];
  NSWindow *w = v.window;
  if (!w) {
    NSRect r = NSMakeRect(-20000, -20000, NSWidth(v.frame), NSHeight(v.frame));
    w = [[NSWindow alloc] initWithContentRect:r
                                    styleMask:NSWindowStyleMaskBorderless
                                      backing:NSBackingStoreBuffered
                                        defer:NO];
    w.releasedWhenClosed = NO;
    OffscreenCanvas *canvas = [[OffscreenCanvas alloc]
        initWithFrame:NSMakeRect(0, 0, NSWidth(v.frame), NSHeight(v.frame))];
    w.contentView = canvas;
    [canvas addSubview:v];
    w.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    [gOffscreenWindows addObject:w];
  }
  [w orderOut:nil];
  NSView *root = w.contentView;
  [root layoutSubtreeIfNeeded];
  NSDate *until = [NSDate dateWithTimeIntervalSinceNow:0.05];
  while ([until timeIntervalSinceNow] > 0) {
    [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:until];
  }
  NSBitmapImageRep *rep =
      [root bitmapImageRepForCachingDisplayInRect:root.bounds];
  [root cacheDisplayInRect:root.bounds toBitmapImageRep:rep];
  [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}]
      writeToFile:[base stringByAppendingString:@".png"]
       atomically:YES];
  NSMutableDictionary *d = [InspectNSView(root) mutableCopy];
  d[@"windowVisible"] = @(w.visible);
  d[@"activationPolicy"] = @([NSApp activationPolicy]);
  [[NSJSONSerialization dataWithJSONObject:d
                                   options:NSJSONWritingPrettyPrinted
                                     error:nil]
      writeToFile:[base stringByAppendingString:@".json"]
       atomically:YES];
  return 0;
}

static int LuaEditOffscreenField(lua_State *L) {
  NSTextField *field = (NSTextField *)ResolveLuaView(L);
  if (![field isKindOfClass:[NSTextField class]]) return 0;
  NSString *text = [NSString stringWithUTF8String:lua_tolstring(L, 2, NULL)];
  BOOL replace = lua_toboolean(L, 3);
  BOOL commit = lua_toboolean(L, 4);
  if (!field.currentEditor) {
    [field.window makeFirstResponder:field];
    [field selectText:nil];
  }
  NSTextView *editor = (NSTextView *)field.currentEditor;
  if (!replace) editor.selectedRange = NSMakeRange(editor.string.length, 0);
  [editor insertText:text replacementRange:editor.selectedRange];
  NSDate *until = [NSDate dateWithTimeIntervalSinceNow:0.05];
  while ([until timeIntervalSinceNow] > 0) {
    [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:until];
  }
  if (commit) [field.window makeFirstResponder:nil];
  return 0;
}

static void InstallOffscreenInspector(lua_State *L, int globalsIdx) {
  gOffscreenWindows = [NSMutableArray array];
  lua_pushcclosure(L, LuaEditOffscreenField, 0);
  lua_setfield(L, globalsIdx, "__edit");
  lua_pushcclosure(L, LuaCaptureOffscreenView, 0);
  lua_setfield(L, globalsIdx, "__capture");
}
