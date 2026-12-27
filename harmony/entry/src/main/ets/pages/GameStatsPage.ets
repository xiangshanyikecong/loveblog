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

import { AppEnv } from '../app/AppEnv';
import { ApiError } from '../core/Format';
import { QueryParam } from '../net/ApiClient';
import { GameMatch, MatchList, PlayerStat } from '../core/Format';
import { Format } from '../core/Format';
import {
  IconBadge,
  LoveErrorView,
  LoveLoadingView,
  LovePill,
  LoveSectionTitle,
  LoveSoftCard,
  PageHeader
} from '../design/Components';

interface GameDefinition {
  key: string;
  label: string;
  emoji: string;
  endpoint: string;
}

const GAME_DEFINITIONS: GameDefinition[] = [
  { key: 'gomoku', label: '五子棋', emoji: 'circle', endpoint: '/cottage/games/gomoku/matches' },
  { key: 'tictactoe', label: '井字棋', emoji: 'x-circle', endpoint: '/cottage/games/tictactoe/matches' },
  { key: 'reversi', label: '黑白棋', emoji: 'circle', endpoint: '/cottage/games/reversi/matches' },
  { key: 'memory', label: '记忆翻牌', emoji: 'cards', endpoint: '/cottage/games/memory/matches' },
  { key: 'linklink', label: '连连看', emoji: 'puzzle', endpoint: '/cottage/games/linklink/matches' },
  { key: 'draw', label: '你画我猜', emoji: 'brush', endpoint: '/cottage/draw/matches' }
];

class GameStatsGroup {
  key: string = '';
  label: string = '';
  emoji: string = '';
  data: MatchList | null = null;
  failed: boolean = false;
}

@Entry
@Component
struct GameStatsPage {
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State error: string = '';
  @State groups: GameStatsGroup[] = [];
  private selfUid: string = '';

  aboutToAppear(): void {
    const profile = AppEnv.getInstance().session.profile;
    this.selfUid = profile !== null ? profile.uid : '';
    this.refresh();
  }

  async refresh(): Promise<void> {
    if (this.groups.length === 0) {
      this.loading = true;
    }
    const next: GameStatsGroup[] = [];
    try {
      for (const definition of GAME_DEFINITIONS) {
        const group = new GameStatsGroup();
        group.key = definition.key;
        group.label = definition.label;
        group.emoji = definition.emoji;
        try {
          group.data = await AppEnv.getInstance().api.get<MatchList>(
            definition.endpoint, [new QueryParam('limit', '20')]
          );
        } catch (error) {
          group.failed = true;
        }
        next.push(group);
      }
      this.groups = next;
      this.error = '';
    } catch (loadError) {
      this.error = ApiError.describe(loadError as Object);
    } finally {
      this.loading = false;
      this.refreshing = false;
    }
  }

  private groupTone(key: string): string {
    if (key === 'gomoku') return 'primary';
    if (key === 'tictactoe') return 'lavender';
    if (key === 'reversi') return 'mint';
    if (key === 'memory') return 'peach';
    if (key === 'linklink') return 'mint';
    return 'primary';
  }

  private endReasonLabel(reason: string | null | undefined): string {
    if (reason === 'five') return '五子连珠';
    if (reason === 'draw') return '平局';
    if (reason === 'count') return '计数胜出';
    if (reason === 'surrender') return '认输';
    if (reason === 'score') return '比分胜出';
    return reason !== null && reason !== undefined ? reason : '结束';
  }

  private matchResult(match: GameMatch): string {
    if (match.is_draw || match.winner_uid === null || match.winner_uid === undefined) {
      return '平局';
    }
    return match.winner_uid === this.selfUid ? '我赢' : '对方赢';
  }

  private recentMatches(group: GameStatsGroup): GameMatch[] {
    if (group.data === null) {
      return [];
    }
    const list = group.data.items.slice();
    list.sort((a: GameMatch, b: GameMatch): number => {
      const ta = Format.parseServerDate(a.created_at) ?? 0;
      const tb = Format.parseServerDate(b.created_at) ?? 0;
      return tb - ta;
    });
    return list.slice(0, 5);
  }

  @Builder
  private groupCard(group: GameStatsGroup) {
    LoveSoftCard() {
      Column({ space: 8 }) {
        Row({ space: 10 }) {
          IconBadge({ name: group.emoji, tone: this.groupTone(group.key), boxSize: 36, iconSize: 18 })
          Text(group.label)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.love_text'))
            .layoutWeight(1)
          if (group.data !== null) {
            LovePill({ text: `${group.data.total} 局`, tone: 'lavender' })
          }
        }
        .width('100%')
        if (group.failed || group.data === null) {
          Text('加载战绩失败')
            .fontSize(12)
            .fontColor($r('app.color.love_secondary'))
        } else {
          Row({ space: 6 }) {
            ForEach(group.data.stats, (stat: PlayerStat) => {
              LovePill({ text: `${stat.nickname} 胜 ${stat.wins}`, tone: 'primary' })
            }, (stat: PlayerStat) => stat.uid)
            LovePill({ text: `平 ${group.data.draws}`, tone: 'secondary' })
          }
          .width('100%')
          if (this.recentMatches(group).length > 0) {
            LoveSectionTitle({ text: '最近对局' })
            ForEach(this.recentMatches(group), (match: GameMatch) => {
              Row({ space: 6 }) {
                Text(this.matchResult(match))
                  .fontSize(12)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(match.winner_uid === this.selfUid && !match.is_draw
                    ? $r('app.color.love_mint') : $r('app.color.love_text'))
                LovePill({ text: this.endReasonLabel(match.end_reason), tone: 'peach' })
                Blank()
                Text(Format.formatDateTime(Format.parseServerDate(match.created_at) ?? Date.now()))
                  .fontSize(10)
                  .fontColor($r('app.color.love_secondary'))
              }
              .width('100%')
              .padding({ top: 2, bottom: 2 })
            }, (match: GameMatch) => match.gmid)
          } else {
            Text('还没有对局记录')
              .fontSize(12)
              .fontColor($r('app.color.love_secondary'))
          }
        }
      }
      .width('100%')
    }
  }

  @Builder
  private pageBody() {
    Scroll() {
      Column({ space: 12 }) {
        if (this.loading) {
          LoveLoadingView()
        } else if (this.error.length > 0 && this.groups.length === 0) {
          LoveErrorView({
            message: this.error,
            onRetry: () => {
              this.refresh();
            }
          })
        } else {
          ForEach(this.groups, (group: GameStatsGroup) => {
            this.groupCard(group)
          }, (group: GameStatsGroup) => group.key)
        }
      }
      .width('100%')
      .padding(16)
    }
    .width('100%')
    .layoutWeight(1)
    .scrollBar(BarState.Off)
  }

  build() {
    Column() {
      PageHeader({ title: '游戏战绩' })
      Refresh({ refreshing: $$this.refreshing }) {
        this.pageBody()
      }
      .onRefreshing(() => {
        this.refresh();
      })
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}
