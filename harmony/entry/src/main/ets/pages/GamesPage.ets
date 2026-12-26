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

import { AppNav } from '../app/Navigation';
import { GameBoardParam } from '../core/RouteParams';
import { LoveSoftCard, PageHeader } from '../design/Components';

interface GameTile {
  emoji: string;
  title: string;
  subtitle: string;
  route: string;
  game?: string;
}

const GAME_TILES: GameTile[] = [
  { emoji: '⚫', title: '五子棋', subtitle: '先连成五子者胜', route: 'pages/GameBoardPage', game: 'gomoku' },
  { emoji: '❌', title: '井字棋', subtitle: '三子连线', route: 'pages/GameBoardPage', game: 'tictactoe' },
  { emoji: '🔵', title: '黑白棋', subtitle: '翻转更多棋子', route: 'pages/GameBoardPage', game: 'reversi' },
  { emoji: '🃏', title: '记忆翻牌', subtitle: '翻开配对的图标', route: 'pages/GameBoardPage', game: 'memory' },
  { emoji: '🧩', title: '连连看', subtitle: '连接相同的色块', route: 'pages/GameBoardPage', game: 'linklink' },
  { emoji: '🖌️', title: '你画我猜', subtitle: '轮流作画与猜词', route: 'pages/DrawGamePage' },
  { emoji: '🎨', title: '协作画板', subtitle: '一起画一幅画', route: 'pages/CanvasBoardPage' },
  { emoji: '🏆', title: '游戏战绩', subtitle: '跨游戏统计与历史', route: 'pages/GameStatsPage' }
];

@Entry
@Component
struct GamesPage {
  private openTile(tile: GameTile): void {
    if (tile.game !== undefined) {
      const params: GameBoardParam = { game: tile.game };
      AppNav.push(tile.route, params);
    } else {
      AppNav.push(tile.route);
    }
  }

  @Builder
  private tileCard(tile: GameTile) {
    Column() {
      LoveSoftCard() {
        Column({ space: 7 }) {
        Row() {
          Text(tile.emoji)
            .fontSize(24)
          Blank()
          Text('›')
            .fontSize(20)
            .fontColor($r('app.color.love_secondary'))
        }
        .width('100%')
        Text(tile.title)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_text'))
          .width('100%')
        Text(tile.subtitle)
          .fontSize(11)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
      }
    }
    .width('48.5%')
    .margin({ bottom: 12 })
    .onClick(() => {
      this.openTile(tile);
    })
  }

  build() {
    Column() {
      PageHeader({ title: '一起玩' })
      Scroll() {
        Column({ space: 12 }) {
          Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween, alignItems: ItemAlign.Start }) {
            ForEach(GAME_TILES, (tile: GameTile) => {
              this.tileCard(tile)
            }, (tile: GameTile) => tile.title)
          }
          .width('100%')
        }
        .width('100%')
        .padding(16)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}
