/*
 * Love Journal - a private journal + blog + real-time interaction platform for couples.
 * Copyright (C) 2026 Love Journal Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU Affero General Public License as published
 * by the Free Software Foundation, version 3 of the License.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU Affero General Public License for more details.
 *
 * You should have received a copy of the GNU Affero General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

export type DataListener = () => void;

class DataListenerEntry {
  id: number = 0;
  topic: string = '';
  listener: DataListener;

  constructor(id: number, topic: string, listener: DataListener) {
    this.id = id;
    this.topic = topic;
    this.listener = listener;
  }
}

export class DataEvents {
  private static entries: DataListenerEntry[] = [];
  private static nextId: number = 1;

  static on(topic: string, listener: DataListener): number {
    const id = DataEvents.nextId;
    DataEvents.nextId += 1;
    DataEvents.entries.push(new DataListenerEntry(id, topic, listener));
    return id;
  }

  static off(id: number): void {
    DataEvents.entries = DataEvents.entries.filter((entry: DataListenerEntry): boolean => entry.id !== id);
  }

  static emit(topic: string): void {
    const snapshot = DataEvents.entries.slice();
    for (const entry of snapshot) {
      if (entry.topic === topic) {
        entry.listener();
      }
    }
  }
}
