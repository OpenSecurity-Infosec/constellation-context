/// Where the skill tools register. A card that adds one fills this list with
/// its tool, and `ToolRegistry.standard` is not edited.
public enum SkillTools {
    public static let all: [any ContextTool] = [ReadSkillTool()]
}
