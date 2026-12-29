/// Where the screen tools register. A card that adds one fills this list with
/// its tool, and `ToolRegistry.standard` is not edited.
public enum ScreenTools {
    public static let all: [any ContextTool] = [AskTool(), LookTool(), ShowTool(), TakeTool(), ReportTool()]
}
