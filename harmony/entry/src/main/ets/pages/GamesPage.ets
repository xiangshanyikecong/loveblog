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

import { AppNav } from '../app/SessionStore';
import { GameBoardParam } from '../core/Format';
import {
  AppIcon,
  CARD_SHADOW_COLOR,
  IconBadge,
  PageHeader
} from '../design/Components';

interface GameTile {
  icon: string;
  tone: string;
  title: string;
  subtitle: string;
  route: string;
  game?: string;
}

const GAME_TILES: GameTile[] = [
  { icon: 'circle', tone: 'primary', title: '五子棋', subtitle: '先连成五子者胜', route: 'pages/GameBoardPage', game: 'gomoku' },
  { icon: 'x-circle', tone: 'lavender', title: '井字棋', subtitle: '三子连线', route: 'pages/GameBoardPage', game: 'tictactoe' },
  { icon: 'circle', tone: 'mint', title: '黑白棋', subtitle: '翻转更多棋子', route: 'pages/GameBoardPage', game: 'reversi' },
  { icon: 'cards', tone: 'peach', title: '记忆翻牌', subtitle: '翻开配对的图标', route: 'pages/GameBoardPage', game: 'memory' },
  { icon: 'puzzle', tone: 'mint', title: '连连看', subtitle: '连接相同的色块', route: 'pages/GameBoardPage', game: 'linklink' },
  { icon: 'brush', tone: 'rose', title: '你画我猜', subtitle: '轮流作画与猜词', route: 'pages/DrawGamePage' },
  { icon: 'palette', tone: 'lavender', title: '协作画板', subtitle: '一起画一幅画', route: 'pages/CanvasBoardPage' },
  { icon: 'trophy', tone: 'gold', title: '游戏战绩', subtitle: '跨游戏统计与历史', route: 'pages/GameStatsPage' }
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
    Column({ space: 9 }) {
      Row() {
        IconBadge({ name: tile.icon, tone: tile.tone, boxSize: 40, iconSize: 20 })
        Blank()
        AppIcon({ name: 'chevron-right', iconSize: 15, color: $r('app.color.love_secondary'), strokeWidth: 2 })
      }
      .alignItems(VerticalAlign.Center)
      .width('100%')
      Text(tile.title)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.love_text'))
        .width('100%')
      Text(tile.subtitle)
        .fontSize(11)
        .fontColor($r('app.color.love_secondary'))
        .lineHeight(16)
        .maxLines(2)
        .width('100%')
    }
    .alignItems(HorizontalAlign.Start)
    .width('48.5%')
    .padding(14)
    .margin({ bottom: 12 })
    .backgroundColor($r('app.color.love_surface'))
    .borderRadius(20)
    .border({ width: 1, color: $r('app.color.love_outline') })
    .shadow({ radius: 10, color: CARD_SHADOW_COLOR, offsetX: 0, offsetY: 3 })
    .onClick(() => {
      this.openTile(tile);
    })
  }

  build() {
    Column() {
      PageHeader({ title: '一起玩' })
      Scroll() {
        Column({ space: 12 }) {
          Column({ space: 4 }) {
            Row({ space: 8 }) {
              Column()
                .width(3)
                .height(16)
                .borderRadius(2)
                .backgroundColor($r('app.color.love_primary'))
              Text('双人小游戏')
                .fontSize(20)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.love_text'))
            }
            .alignItems(VerticalAlign.Center)
            Text('轮流对战，或一起完成一幅画')
              .fontSize(13)
              .fontColor($r('app.color.love_secondary'))
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')

          Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween, alignItems: ItemAlign.Start }) {
            ForEach(GAME_TILES, (tile: GameTile) => {
              this.tileCard(tile)
            }, (tile: GameTile) => tile.title)
          }
          .width('100%')
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 8, bottom: 20 })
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
