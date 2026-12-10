import { KeyCode } from '@kit.InputKit';

export const MICROPHONE_SHORTCUT = 'Ctrl+M';
export const SPEAKER_SHORTCUT = 'Ctrl+Shift+D';
export const CHANNELS_SHORTCUT = 'Ctrl+Shift+L';

export type WorkspaceShortcut = 'escape' | 'microphone' | 'speaker' | 'channels';

export interface WorkspaceShortcutContext {
  enabled: boolean;
  editingText: boolean;
  layerOpen: boolean;
  dismissible: boolean;
  callActive: boolean;
  canFocusChannels: boolean;
}

export function isContextMenuKey(event: KeyEvent): boolean {
  if (event.keyCode !== KeyCode.KEYCODE_MENU && event.keyCode !== KeyCode.KEYCODE_F10) return false;
  if (event.type !== KeyType.Down || event.metaKey !== 0 || event.getModifierKeyState?.(['Ctrl']) ||
    event.getModifierKeyState?.(['Alt'])) return false;
  const shift = event.getModifierKeyState?.(['Shift']) === true;
  return (!shift && event.keyCode === KeyCode.KEYCODE_MENU) || (shift && event.keyCode === KeyCode.KEYCODE_F10);
}

export function resolveWorkspaceShortcut(event: KeyEvent, context: WorkspaceShortcutContext):
  WorkspaceShortcut | undefined {
  if (!context.enabled || event.type !== KeyType.Down || event.metaKey !== 0) return undefined;
  const code = event.keyCode;
  if (code !== KeyCode.KEYCODE_ESCAPE && code !== KeyCode.KEYCODE_M && code !== KeyCode.KEYCODE_D &&
    code !== KeyCode.KEYCODE_L) return undefined;
  const ctrl = event.getModifierKeyState?.(['Ctrl']) === true;
  const shift = event.getModifierKeyState?.(['Shift']) === true;
  const alt = event.getModifierKeyState?.(['Alt']) === true;
  if (alt) return undefined;
  if (code === KeyCode.KEYCODE_ESCAPE) return !ctrl && !shift && context.dismissible ? 'escape' : undefined;
  if (!ctrl || context.editingText || context.layerOpen) return undefined;
  if (code === KeyCode.KEYCODE_M && !shift && context.callActive) return 'microphone';
  if (code === KeyCode.KEYCODE_D && shift && context.callActive) return 'speaker';
  if (code === KeyCode.KEYCODE_L && shift && context.canFocusChannels) return 'channels';
  return undefined;
}

export class WorkspaceShortcutKeys {
  private readonly held: Set<number> = new Set();

  read(event: KeyEvent, context: WorkspaceShortcutContext): WorkspaceShortcut | 'held' | undefined {
    if (event.type !== KeyType.Down) {
      this.release(event.keyCode);
      return undefined;
    }
    if (!context.enabled || (context.editingText && event.keyCode !== KeyCode.KEYCODE_ESCAPE)) return undefined;
    if (this.held.has(event.keyCode)) return 'held';
    const action = resolveWorkspaceShortcut(event, context);
    if (action !== undefined) this.held.add(event.keyCode);
    return action;
  }

  release(keyCode: number): void {
    this.held.delete(keyCode);
  }

  reset(): void {
    this.held.clear();
  }
}
