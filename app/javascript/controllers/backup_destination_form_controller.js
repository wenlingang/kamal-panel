import { Controller } from "@hotwired/stimulus"

// Shows only the fields the chosen provider uses. Hidden fields are disabled too, so two fields
// with the same name (the S3 region box and the OSS region list) never both reach the server.
export default class extends Controller {
  static targets = ["provider", "section"]

  connect() {
    this.toggle()
  }

  toggle() {
    const provider = this.providerTarget.value
    this.sectionTargets.forEach((section) => {
      const shown = section.dataset.providers.split(" ").includes(provider)
      section.hidden = !shown
      section.querySelectorAll("input, select, textarea").forEach((field) => { field.disabled = !shown })
    })
  }
}
