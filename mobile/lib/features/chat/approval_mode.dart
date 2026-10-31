const approvalModes = ['ask', 'assist', 'full'];
String approvalModeLabel(String mode) => switch (mode) {
  'ask' => '请求审批',
  'full' => '完全访问权限',
  _ => '帮我审批',
};
String approvalModeDescription(String mode) => switch (mode) {
  'ask' => '读取通常直接进行，其他操作按已记住的规则或请求你确认。',
  'full' => '自动执行命令和文件修改，访问范围可能超出项目目录。',
  _ => '由所选 Agent 按原生策略执行常规操作，必要时仍会询问。',
};
