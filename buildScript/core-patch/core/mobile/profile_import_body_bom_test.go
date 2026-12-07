package mobile

import "testing"

// A file shared from another editor commonly starts with a UTF-8 BOM;
// body detection must strip it before choosing a parser.
func TestProfileImportBodyLeadingBOM(t *testing.T) {
	link := "\uFEFFss://YWVzLTI1Ni1nY206cGFzcw@example.com:8388#Node"
	nodes, err := profileImportBody(link)
	if err != nil {
		t.Fatalf("BOM-prefixed link rejected: %v", err)
	}
	if len(nodes) != 1 || nodes[0].Type != "shadowsocks" || nodes[0].Name != "Node" {
		t.Fatalf("nodes = %+v", nodes)
	}
}
