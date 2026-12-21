resource "azurerm_resource_group" "this" {
  name = "rg"
}

resource "random_id" "x" {
  byte_length = 2
}
