import { Controller } from "@hotwired/stimulus"

// Adds a blank "new variable" row to the .kamal/secrets table on the app edit page.
export default class extends Controller {
  static targets = ["body", "template"]

  add() {
    this.bodyTarget.querySelector(".secret-empty")?.remove()
    this.bodyTarget.append(this.templateTarget.content.cloneNode(true))
    this.bodyTarget.lastElementChild.querySelector("input")?.focus()
  }
}
