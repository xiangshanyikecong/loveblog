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

export interface ArticleDetailParam {
  aid: string;
}

export interface ArticleEditorParam {
  aid?: string;
}

export interface ArticleVersionsParam {
  aid: string;
}

export interface AlbumDetailParam {
  albId: string;
}

export interface AlbumEditorParam {
  albId?: string;
}

export interface GameBoardParam {
  game: string;
}
