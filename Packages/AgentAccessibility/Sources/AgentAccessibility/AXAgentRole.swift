public enum AXAgentRole {
    public static let actionable: Set<String> = ["button", "switch", "checkbox", "radio", "tab", "link", "text_field", "search_field", "slider", "stepper", "popup", "menu_item", "row", "cell", "disclosure", "segment"]
    public static let pressable: Set<String> = ["button", "switch", "checkbox", "radio", "tab", "link", "popup", "menu_item", "row", "cell", "disclosure", "segment"]
    public static let editable: Set<String> = ["text_field", "search_field", "slider", "stepper"]
    public static let scrollable: Set<String> = ["list", "table", "scroll"]
}
